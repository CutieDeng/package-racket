#lang reader tstring/lang/reader racket/base

(require file/tar
         file/md5
         file/sha1
         json
         net/uri-codec
         setup/getinfo
         net/url
         racket/cmdline
         racket/file
         racket/list
         racket/match
         racket/path
         racket/place
         racket/port
         racket/runtime-path
         racket/string
         racket/system)

;; Style note:
;; Complex blocks use an explicit begin body plus a single-line closing
;; parenthesis with an end comment. That keeps Racket structure readable in a
;; C-style block-scanning workflow.

(define managed-marker-suffix ".package-racket-managed")
(define-runtime-path script-dir ".")

(define package-cache-modes
  '("cached" "postinstall"))

(define package-default-cache-mode
  "cached")

(define (cached-package-name package-name)
  f"{package-name}-cached")

(define (validate-package-cache-mode who cache-mode)
  (begin
    (unless (member cache-mode package-cache-modes)
      (raise-user-error who "~a"
                        f"cache mode must be postinstall or cached: {cache-mode}")
    ) ; end unless supported cache mode
    cache-mode
  ) ; end begin validate-package-cache-mode
) ; end define validate-package-cache-mode

(define (package-cache-mode-rank cache-mode)
  (begin
    (validate-package-cache-mode 'package-cache-mode-rank cache-mode)
    (if (string=? cache-mode "cached") "2" "1")
  ) ; end begin package cache mode rank
) ; end define package-cache-mode-rank

(struct cfg
  (targets
   racket-root
   make-dir
   package-config
   source-version
   formula-version
   package-name
   release
   prefix
   artifact-dir
   work-dir
   stage-dir
   install-root
   jobs
   skip-build?
   keep-work?
   dry-run?
   make-bin
   tar-bin
   dpkg-deb-bin
   ar-bin
   xz-bin
   deb-backend
   rpmbuild-bin
   rpm-bin
   createrepo-bin
   deb-arch
   rpm-system
   rpm-release
   rpm-arch
   maintainer
   summary
   license
   url
   bottle-root-url
   homebrew-tap
   formula
   update-formula?
   formula-build-mode
   brew-ci-config
   source-release-config
   source-release-repo
   source-release-tag
   source-release-asset
   source-release-token-file
   apt-release-config
   apt-release-repo
   apt-release-tag
   apt-release-asset
   apt-release-token-file
   deb-repo-config
   deb-ci-config
   rpm-repo-config
   rpm-ci-config
   windows-ci-config
   deb-repo-root
   deb-system
   deb-release
   rpm-repo-root
   windows-repo-root
   rpm-repo-id
   rpm-repo-name
   rpm-repo-baseurl
   rpm-repo-enabled?
   rpm-repo-gpgcheck?
   replace-release-asset
   release-token-env
   release-tag
   release-config
   release-plan-out
   release-ci-root
   notify-root
   create-release?
   prerelease?
   ruby-bin
   with-docs?
   brew-packages
   make-args)
  #:transparent)

(module+ test
  (require rackunit))

(define (println/flush msg)
  (displayln msg)
  (flush-output))

(define (write-text-file! path content)
  (begin
    (call-with-output-file path
      #:exists 'truncate/replace
      (lambda (out)
        (display content out)
      ) ; end lambda out
    ) ; end call-with-output-file
  ) ; end begin write-text-file!
) ; end define write-text-file!

(define (write-executable-text-file! path content)
  (begin
    (write-text-file! path content)
    (file-or-directory-permissions path #o755)
  ) ; end begin write-executable-text-file!
) ; end define write-executable-text-file!

(define (complete-path* p)
  (simplify-path (path->complete-path p)))

(define (clean-path-string p)
  (path->string (complete-path* p)))

(define (empty-directory? path)
  (null? (directory-list path)))

(define (path-basename path)
  (define-values (base name must-be-dir?) (split-path (complete-path* path)))
  (cond
    [(path? name) (path->string name)]
    [(eq? name 'same) "same"]
    [(eq? name 'up) "up"]
    [else "path"]))

(define (homebrew-tap-name tap-path)
  (begin
    (define tap-dir (complete-path* tap-path))
    (define owner-dir (or (path-only tap-dir)
                          (raise-user-error 'homebrew-tap-name "~a" f"tap path has no parent: {(clean-path-string tap-dir)}")))
    (define owner (path-basename owner-dir))
    (define repo-dir (path-basename tap-dir))
    (define repo
      (if (string-prefix? repo-dir "homebrew-")
          (substring repo-dir (string-length "homebrew-"))
          repo-dir))
    f"{owner}/{repo}"
  ) ; end begin homebrew-tap-name
) ; end define homebrew-tap-name

(define (managed-marker-path dir)
  (define d (complete-path* dir))
  (define parent (or (path-only d) (current-directory)))
  (build-path parent f".{(path-basename d)}-{managed-marker-suffix}"))

(define (write-marker! marker dir)
  (begin
    (make-directory* (or (path-only marker) (current-directory)))
    (write-text-file!
     marker
     f"managed by package-racket.rkt for {(clean-path-string dir)}
")
  ) ; end begin write-marker!
) ; end define write-marker!

(define (clear-managed-dir! who dir)
  (begin
    (define d (complete-path* dir))
    (define marker (managed-marker-path d))
    (make-directory* (or (path-only d) (current-directory)))
    (cond
      [(directory-exists? d)
       (cond
         [(file-exists? marker)
          (delete-directory/files d)]
         [(empty-directory? d)
          (delete-directory d)]
         [else
          (raise-user-error who "~a"
                            f"directory exists and is not managed by this tool: {(clean-path-string d)}")]
       ) ; end cond existing directory
      ]
      [(file-exists? d)
       (raise-user-error who "~a"
                         f"path exists but is not a directory: {(clean-path-string d)}")]
      [else
       (void)]
    ) ; end cond path state
    (write-marker! marker d)
  ) ; end begin clear-managed-dir!
) ; end define clear-managed-dir!

(define (reset-managed-dir! who dir)
  (clear-managed-dir! who dir)
  (make-directory* dir))

(define (delete-managed-dir-if-present! dir)
  (begin
    (define d (complete-path* dir))
    (define marker (managed-marker-path d))
    (when (and (directory-exists? d) (file-exists? marker))
      (delete-directory/files d)
      (delete-file marker)
    ) ; end when managed directory exists
  ) ; end begin delete-managed-dir-if-present!
) ; end define delete-managed-dir-if-present!

(define (assert-directory who p)
  (unless (directory-exists? p)
    (raise-user-error who "~a" f"directory does not exist: {(clean-path-string p)}")))

(define (assert-file who p)
  (unless (file-exists? p)
    (raise-user-error who "~a" f"file does not exist: {(clean-path-string p)}")))

(define (assert-nonempty-file who p)
  (assert-file who p)
  (when (zero? (file-size p))
    (raise-user-error who "~a" f"file is empty: {(clean-path-string p)}")))

(define (assert-nonempty-directory who p)
  (assert-directory who p)
  (when (empty-directory? p)
    (raise-user-error who "~a" f"directory is empty: {(clean-path-string p)}")))

(define (assert-writable-directory who p)
  (assert-directory who p)
  (define probe (make-temporary-file ".package-racket-write-test~a" #f p))
  (delete-file probe))

(define (resolve-executable who program)
  (or (find-executable-path program)
      (raise-user-error who "~a" f"executable not found in PATH: {program}")))

(define (assert-executable who program)
  (resolve-executable who program)
  (void))

(define (shell-quote s)
  (define str (if (path? s) (path->string s) s))
  (cond
    [(regexp-match? #rx"^[A-Za-z0-9_./:=+@%,-]+$" str) str]
    [else f"'{(regexp-replace* #rx"'" str "'\\''")}'"]))

(define (shell-single-quoted s)
  (begin
    (define str (if (path? s) (path->string s) s))
    (define single-quote (integer->char 39))
    (define double-quote (integer->char 34))
    (define quote-mark (string single-quote))
    (define quote-escape
      (list->string (list single-quote double-quote single-quote double-quote single-quote)))
    (string-append quote-mark
                   (string-join (string-split str quote-mark #:trim? #f) quote-escape)
                   quote-mark)
  ) ; end begin shell-single-quoted
) ; end define shell-single-quoted

(define (command-line-string program args)
  (string-join (map shell-quote (cons program args)) " "))

(define (run! who program args #:dry-run? dry-run?)
  (begin
    (println/flush f"$ {(command-line-string program args)}")
    (unless dry-run?
      (define executable (resolve-executable who program))
      (define ok? (apply system* executable args))
      (unless ok?
        (raise-user-error who "~a" f"command failed: {(command-line-string program args)}")
      ) ; end unless command ok
    ) ; end unless dry-run
  ) ; end begin run!
) ; end define run!

(define (capture! who program args)
  (begin
    (define executable (resolve-executable who program))
    (define-values (proc out in err)
      (apply subprocess #f #f #f executable args)
    ) ; end define-values proc/out/in/err
    (close-output-port in)
    (define stdout (port->string out))
    (define stderr (port->string err))
    (subprocess-wait proc)
    (define status (subprocess-status proc))
    (close-input-port out)
    (close-input-port err)
    (unless (zero? status)
      (raise-user-error who "~a"
                        f"command failed with exit {status}: {(command-line-string program args)}
{stderr}")
    ) ; end unless command success
    stdout
  ) ; end begin capture!
) ; end define capture!

(define (bytes->lower-hex bs)
  (define digits "0123456789abcdef")
  (list->string
   (for*/list ([b (in-bytes bs)]
               [n (in-list (list (arithmetic-shift b -4)
                                 (bitwise-and b #xF)))])
     (string-ref digits n))))

(define (sha256-file path)
  (call-with-input-file path
    (lambda (in)
      (bytes->lower-hex (sha256-bytes in)))))

(define (read-racket-version racket-root)
  (define version-file (build-path racket-root "racket" "src" "version" "racket_version.h"))
  (assert-file 'read-racket-version version-file)
  (define content (file->string version-file))
  (define (macro-int name)
    (define rx (pregexp f"#define[ \t]+{(regexp-quote name)}[ \t]+([0-9]+)"))
    (match (regexp-match rx content)
      [(list _ n) (string->number n)]
      [_ (raise-user-error 'read-racket-version "~a"
                           f"could not find {name} in {(clean-path-string version-file)}")]))
  (define x (macro-int "MZSCHEME_VERSION_X"))
  (define y (macro-int "MZSCHEME_VERSION_Y"))
  (define z (macro-int "MZSCHEME_VERSION_Z"))
  (define w (macro-int "MZSCHEME_VERSION_W"))
  (cond
    [(not (zero? w)) f"{x}.{y}.{z}.{w}"]
    [(not (zero? z)) f"{x}.{y}.{z}"]
    [else f"{x}.{y}"]))

(define (assert-version-string who label version)
  (begin
    (unless (and (string? version)
                 (regexp-match? #px"^[0-9]+([.][0-9]+)*$" version))
      (raise-user-error who "~a"
                        f"{label} must be a dotted numeric version such as 9.2.2 or 9.2.2.1: {version}")
    ) ; end unless dotted numeric version
    version
  ) ; end begin assert-version-string
) ; end define assert-version-string

(define (catalog-lookup-version version)
  (match (regexp-match #px"^([0-9]+[.][0-9]+)" version)
    [(list _ v) v]
    [_ version]))

(define (read-package-formula-version package-config)
  (begin
    (define raw (read-rktd-hash 'read-package-config package-config))
    (assert-version-string 'read-package-config
                           'formula-version
                           (config-required-string 'read-package-config raw 'formula-version))
  ) ; end begin read-package-formula-version
) ; end define read-package-formula-version

(define (read-package-source-version package-config)
  (begin
    (define raw (read-rktd-hash 'read-package-config package-config))
    (assert-version-string 'read-package-config
                           'source-version
                           (config-required-string 'read-package-config raw 'source-version))
  ) ; end begin read-package-source-version
) ; end define read-package-source-version

(define (assert-racket-root racket-root)
  (assert-directory 'main (build-path racket-root "racket" "src"))
  (assert-directory 'main (build-path racket-root "racket" "collects"))
  (assert-file 'main (build-path racket-root "racket" "src" "version" "racket_version.h")))

(define (assert-make-dir make-dir)
  (assert-directory 'main make-dir)
  (assert-file 'main (build-path make-dir "Makefile")))

(define (normalize-targets raw-targets)
  (begin
    (define pieces
      (for*/list ([raw (in-list raw-targets)]
                  [piece (in-list (string-split raw ","))]
                  #:when (not (string=? "" (string-trim piece))))
        (string-downcase (string-trim piece))
      ) ; end for*/list pieces
    ) ; end define pieces
    (when (null? pieces)
      (raise-user-error 'main "missing --target; use release-plan, release-ci, brew, brew-ci, source-release, apt, apt-release, deb-spec, deb-ci, rpm, rpm-spec, rpm-ci, rpm-repo, windows-portable-ci, or all")
    ) ; end when missing target
    (define expanded
      (append-map
       (lambda (target)
         (match target
           ["all" '("brew" "apt" "rpm")]
           [(or "release-plan" "release-ci" "brew" "apt" "apt-release" "deb-spec" "deb-ci" "rpm" "rpm-spec" "rpm-ci" "rpm-repo" "brew-ci" "source-release" "windows-portable-ci") (list target)]
           [_ (raise-user-error 'main "~a" f"unknown --target: {target}")]
         ) ; end match target
       ) ; end lambda target
       pieces
      ) ; end append-map
    ) ; end define expanded
    (filter (lambda (target) (member target expanded string=?))
            '("release-plan" "release-ci" "brew-ci" "brew" "source-release" "apt" "apt-release" "deb-spec" "deb-ci" "rpm-spec" "rpm-ci" "rpm" "rpm-repo" "windows-portable-ci"))
  ) ; end begin normalize-targets
) ; end define normalize-targets

(define (racket-root-free-target? target)
  (or (string=? target "release-plan")
      (string=? target "release-ci")
      (string=? target "source-release")
      (string=? target "apt-release")
      (string=? target "deb-spec")
      (string=? target "deb-ci")
      (string=? target "rpm")
      (string=? target "rpm-spec")
      (string=? target "rpm-ci")
      (string=? target "rpm-repo")
      (string=? target "windows-portable-ci")))

(define (needs-racket-root? targets)
  (not (andmap racket-root-free-target? targets)))

(define (needs-homebrew-tap? targets)
  (or (member "brew" targets string=?)
      (member "brew-ci" targets string=?)))

(define (needs-bottle-root-url? targets)
  (or (member "brew" targets string=?)
      (member "brew-ci" targets string=?)))

(define (target-selected? c target)
  (and (member target (cfg-targets c) string=?) #t))

(define (needs-rpm-repo-config? targets)
  (or (member "rpm-spec" targets string=?)
      (member "rpm-ci" targets string=?)
      (member "rpm-repo" targets string=?)))

(define (needs-deb-repo-config? targets)
  (or (member "deb-spec" targets string=?)
      (member "deb-ci" targets string=?)))

(define (needs-deb-ci-config? targets)
  (member "deb-ci" targets string=?))

(define (needs-rpm-ci-config? targets)
  (member "rpm-ci" targets string=?))

(define (needs-windows-ci-config? targets)
  (member "windows-portable-ci" targets string=?))

(define (needs-rpm-target? targets)
  (or (member "rpm-spec" targets string=?)
      (member "rpm" targets string=?)
      (member "rpm-repo" targets string=?)))

(define (prefix-relative-elements prefix)
  (define trimmed (regexp-replace #rx"^/+" prefix ""))
  (when (string=? trimmed "")
    (raise-user-error 'main "prefix must not be /"))
  (string-split trimmed "/" #:trim? #t))

(define (prefix-install-path install-root prefix)
  (apply build-path install-root (prefix-relative-elements prefix)))

(define (assert-prefix prefix)
  (unless (absolute-path? (string->path prefix))
    (raise-user-error 'main "~a" f"--prefix must be absolute: {prefix}"))
  (void))

(define rpm-shared-directories
  '("/bin"
    "/boot"
    "/dev"
    "/etc"
    "/lib"
    "/lib64"
    "/opt"
    "/run"
    "/sbin"
    "/usr"
    "/usr/bin"
    "/usr/etc"
    "/usr/games"
    "/usr/include"
    "/usr/lib"
    "/usr/lib64"
    "/usr/libexec"
    "/usr/local"
    "/usr/sbin"
    "/usr/share"
    "/usr/share/applications"
    "/usr/share/doc"
    "/usr/share/icons"
    "/usr/share/icons/hicolor"
    "/usr/share/man"
    "/usr/share/man/man1"
    "/usr/share/man/man2"
    "/usr/share/man/man3"
    "/usr/share/man/man4"
    "/usr/share/man/man5"
    "/usr/share/man/man6"
    "/usr/share/man/man7"
    "/usr/share/man/man8"
    "/var"))

(define (rpm-shared-directory? installed-path)
  (member installed-path rpm-shared-directories string=?))

(define (installed-path-under-prefix? installed-path prefix)
  (or (string=? installed-path prefix)
      (string-prefix? installed-path f"{prefix}/")))

(define (installed-path-string install-root path)
  (begin
    (define rel (find-relative-path (complete-path* install-root)
                                    (complete-path* path)))
    (define rel-str (path->string rel))
    (when (or (absolute-path? rel)
              (string=? rel-str "")
              (string-prefix? rel-str ".."))
      (raise-user-error 'rpm-file-list "~a"
                        f"path is outside install root: {(clean-path-string path)}")
    ) ; end when unsafe relative path
    (string-append "/" rel-str)
  ) ; end begin installed-path-string
) ; end define installed-path-string

(define (rpm-file-list-quote installed-path)
  (begin
    (define escaped-percent (regexp-replace* #rx"%" installed-path "%%"))
    (cond
      [(regexp-match? #rx"^[A-Za-z0-9_./+@%=-]+$" escaped-percent)
       escaped-percent]
      [else
       (define escaped-quotes (regexp-replace* #rx"\"" escaped-percent "\\\\\""))
       (string-append "\"" escaped-quotes "\"")]
    ) ; end cond quote needed
  ) ; end begin rpm-file-list-quote
) ; end define rpm-file-list-quote

(define (rpm-file-list c)
  (begin
    (define root (cfg-install-root c))
    (define prefix (cfg-prefix c))
    (assert-nonempty-directory 'rpm-file-list root)
    (define entries '())
    (define (record! path type)
      (begin
        (define installed (installed-path-string root path))
        (unless (installed-path-under-prefix? installed prefix)
          (raise-user-error 'rpm-file-list "~a"
                            f"staged path is outside --prefix {prefix}: {installed}")
        ) ; end unless path under prefix
        (match type
          ['directory
           (unless (rpm-shared-directory? installed)
             (set! entries (cons f"%dir {(rpm-file-list-quote installed)}" entries))
           ) ; end unless shared directory
          ]
          [(or 'file 'link)
           (set! entries (cons (rpm-file-list-quote installed) entries))
          ]
          [other
           (raise-user-error 'rpm-file-list "~a"
                             f"unsupported staged file type {other}: {(clean-path-string path)}")]
        ) ; end match type
      ) ; end begin record
    ) ; end define record!
    (define (walk path)
      (begin
        (define type (file-or-directory-type path))
        (record! path type)
        (when (eq? type 'directory)
          (for ([child (in-list (sort (directory-list path #:build? #t)
                                      string<?
                                      #:key path->string))])
            (walk child)
          ) ; end for child
        ) ; end when directory
      ) ; end begin walk
    ) ; end define walk
    (for ([child (in-list (sort (directory-list root #:build? #t)
                                string<?
                                #:key path->string))])
      (walk child)
    ) ; end for root child
    (define sorted-entries (sort entries string<?))
    (when (null? sorted-entries)
      (raise-user-error 'rpm-file-list "~a"
                        f"RPM file list is empty under {(clean-path-string root)}")
    ) ; end when empty file list
    sorted-entries
  ) ; end begin rpm-file-list
) ; end define rpm-file-list

(define (write-rpm-file-list! c manifest-path entries)
  (begin
    (write-text-file! manifest-path
                      (string-append (string-join entries "\n") "\n"))
    (assert-nonempty-file 'write-rpm-file-list! manifest-path)
  ) ; end begin write-rpm-file-list!
) ; end define write-rpm-file-list!

(define (assert-bottle-root-url root-url)
  (begin
    (unless (and (string? root-url) (not (string=? root-url "")))
      (raise-user-error 'main "--bottle-root-url must be a non-empty string")
    ) ; end unless non-empty bottle root url
    (unless (string-prefix? root-url "https://")
      (raise-user-error 'main "~a" f"--bottle-root-url must start with https://: {root-url}")
    ) ; end unless https bottle root url
    (when (or (string-contains? root-url " ")
              (string-contains? root-url "\"")
              (string-contains? root-url "'"))
      (raise-user-error 'main "~a" f"--bottle-root-url contains unsafe characters: {root-url}")
    ) ; end when unsafe bottle root url
    (when (string-suffix? root-url "/")
      (raise-user-error 'main "~a" f"--bottle-root-url must not end with /: {root-url}")
    ) ; end when trailing slash bottle root url
  ) ; end begin assert-bottle-root-url
) ; end define assert-bottle-root-url

(define formula-build-modes
  '("incremental" "full"))

(define (assert-formula-build-mode mode)
  (unless (member mode formula-build-modes string=?)
    (raise-user-error 'main "~a"
                      f"--formula-build-mode must be incremental or full: {mode}")
  ) ; end unless valid formula build mode
) ; end define assert-formula-build-mode

(define (normalize-rpm-arch arch)
  (begin
    (define normalized (string-downcase (string-trim arch)))
    (match normalized
      [(or "x86_64" "x64" "amd64") "x86_64"]
      [(or "aarch64" "arm64") "aarch64"]
      [_ (raise-user-error 'main "~a"
                           f"--rpm-arch must be x86_64, amd64, x64, aarch64, or arm64: {arch}")]
    ) ; end match normalized arch
  ) ; end begin normalize-rpm-arch
) ; end define normalize-rpm-arch

(define (normalize-deb-arch arch)
  (begin
    (define normalized (string-downcase (string-trim arch)))
    (match normalized
      [(or "amd64" "x86_64" "x64") "amd64"]
      [(or "arm64" "aarch64") "arm64"]
      [_ (raise-user-error 'main "~a"
                           f"--deb-arch must be amd64, x86_64, x64, arm64, or aarch64: {arch}")]
    ) ; end match normalized deb arch
  ) ; end begin normalize-deb-arch
) ; end define normalize-deb-arch

(define deb-supported-systems
  '("debian12" "ubuntu2204" "ubuntu2404"))

(define (assert-deb-system system)
  (begin
    (unless (and (string? system)
                 (member system deb-supported-systems string=?))
      (raise-user-error 'main "~a"
                        f"--deb-system must be one of {(string-join deb-supported-systems ", ")}: {system}")
    ) ; end unless supported deb system
    system
  ) ; end begin assert-deb-system
) ; end define assert-deb-system

(define (assert-deb-release release)
  (begin
    (unless (and (string? release)
                 (regexp-match? #px"^[0-9][A-Za-z0-9+~_-]*$" release))
      (raise-user-error 'main "~a"
                        f"--deb-release must start with a digit and contain only letters, digits, _, +, ~, or -: {release}")
    ) ; end unless valid deb release
    release
  ) ; end begin assert-deb-release
) ; end define assert-deb-release

(define rpm-supported-systems
  '("el9" "fc40" "fc41" "fc43" "fc44" "openeuler2203" "openeuler2403"))

(define (assert-rpm-system system)
  (begin
    (unless (and (string? system)
                 (member system rpm-supported-systems string=?))
      (raise-user-error 'main "~a"
                        f"--rpm-system must be one of {(string-join rpm-supported-systems ", ")}: {system}")
    ) ; end unless supported rpm system
    system
  ) ; end begin assert-rpm-system
) ; end define assert-rpm-system

(define (assert-rpm-release release)
  (begin
    (unless (and (string? release)
                 (regexp-match? #px"^[0-9][0-9A-Za-z_+~-]*$" release))
      (raise-user-error 'main "~a"
                        f"--rpm-release must start with a digit and use only letters, digits, _, +, ~, or -: {release}")
    ) ; end unless syntactically safe rpm release
    release
  ) ; end begin assert-rpm-release
) ; end define assert-rpm-release

(define (rpm-full-release release system)
  f"{release}.{system}")

; Maps an RPM target system to the /etc/os-release identity its build container
; must report, so a matrix entry cannot pair a container image with the wrong
; --rpm-system. Adding a supported system without extending this mapping is a
; hard error rather than a silently skipped check.
(define (rpm-system-os-release-expectation system)
  (begin
    (assert-rpm-system system)
    (cond
      [(string=? system "el9")
       (cons '("centos" "rhel" "rocky" "almalinux") "9")]
      [(regexp-match #px"^fc([0-9]+)$" system)
       => (lambda (m) (cons '("fedora") (cadr m)))]
      [(regexp-match #px"^openeuler([0-9]{2})([0-9]{2})$" system)
       => (lambda (m) (cons '("openeuler") f"{(cadr m)}.{(caddr m)}"))]
      [else
       (raise-user-error 'rpm-system-os-release-expectation "~a"
                         f"no /etc/os-release expectation is defined for rpm system: {system}")]
    ) ; end cond rpm system os-release expectation
  ) ; end begin rpm-system-os-release-expectation
) ; end define rpm-system-os-release-expectation

(define (rpm-ci-os-release-case-arms)
  (apply
   string-append
   (for/list ([system (in-list rpm-supported-systems)])
     (define expectation (rpm-system-os-release-expectation system))
     f"            {system}) expected_ids='{(string-join (car expectation) " ")}'; expected_version_prefix='{(cdr expectation)}' ;;\n"
   ) ; end for/list os-release case arm
  ) ; end apply string-append os-release case arms
) ; end define rpm-ci-os-release-case-arms

(define (path-contained-in? child parent)
  (define parent-str (path->string (path->directory-path (complete-path* parent))))
  (define child-str (path->string (complete-path* child)))
  (string-prefix? child-str parent-str))

(define (regexp-match-count rx content)
  (length (regexp-match* rx content)))

(define (regexp-first-start rx content)
  (match (regexp-match-positions rx content)
    [(list (cons start _)) start]
    [_ #f]))

(define (validate-formula-version-before-sha! who content formula-path)
  (begin
    (define version-start (regexp-first-start #px"(?m:^  version \"[^\"]+\")" content))
    (define sha-start (regexp-first-start #px"(?m:^  sha256 \"[0-9a-f]{64}\")" content))
    (when (and version-start sha-start (not (< version-start sha-start)))
      (raise-user-error who "~a"
                        f"formula version line must appear before source sha256 line: {(clean-path-string formula-path)}")
    ) ; end when version appears after sha
  ) ; end begin validate-formula-version-before-sha!
) ; end define validate-formula-version-before-sha!

(define (build-install-root! c)
  (begin
    (define root (cfg-install-root c))
    (cond
      [(cfg-skip-build? c)
       (unless (cfg-dry-run? c)
         (assert-directory 'apt/rpm root)
         (assert-nonempty-directory 'apt/rpm (prefix-install-path root (cfg-prefix c)))
       ) ; end unless dry-run skip-build
      ]
      [else
       (unless (cfg-dry-run? c)
         (assert-make-dir (cfg-make-dir c))
         (reset-managed-dir! 'build-install-root! root)
       ) ; end unless dry-run prepare build root
       (define args
         (append
          (list "-C" (clean-path-string (cfg-make-dir c))
                "unix-style"
                f"PREFIX={(cfg-prefix c)}"
                f"DESTDIR={(clean-path-string root)}"
                f"JOBS={(cfg-jobs c)}")
          (cfg-make-args c)
         ) ; end append make args
       ) ; end define args
       (run! 'build-install-root! (cfg-make-bin c) args #:dry-run? (cfg-dry-run? c))
       (unless (cfg-dry-run? c)
         (assert-nonempty-directory 'build-install-root! (prefix-install-path root (cfg-prefix c)))
       ) ; end unless dry-run validate install root
      ]
    ) ; end cond build-install-root!
  ) ; end begin build-install-root!
) ; end define build-install-root!

(define (write-deb-control! c deb-root)
  (begin
    (define debian-dir (build-path deb-root "DEBIAN"))
    (make-directory* debian-dir)
    (define control-path (build-path debian-dir "control"))
    (write-text-file!
     control-path
     f"Package: {(cfg-package-name c)}
Version: {(cfg-formula-version c)}-{(cfg-release c)}
Section: devel
Priority: optional
Architecture: {(cfg-deb-arch c)}
Maintainer: {(cfg-maintainer c)}
Homepage: {(cfg-url c)}
Description: {(cfg-summary c)}
 Racket packaged from a local checkout.
"
    )
    (validate-deb-control! c control-path)
  ) ; end begin write-deb-control!
) ; end define write-deb-control!

(define (validate-deb-control! c control-path)
  (begin
    (assert-nonempty-file 'validate-deb-control! control-path)
    (define content (file->string control-path))
    (for ([needle (in-list (list f"Package: {(cfg-package-name c)}"
                                 f"Version: {(cfg-formula-version c)}-{(cfg-release c)}"
                                 f"Architecture: {(cfg-deb-arch c)}"
                                 f"Description: {(cfg-summary c)}"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-deb-control! "~a"
                          f"generated control file is missing: {needle}")
      ) ; end unless needle present
    ) ; end for needle
  ) ; end begin validate-deb-control!
) ; end define validate-deb-control!

(define (deb-relative-path root path)
  (begin
    (define rel (find-relative-path (complete-path* root)
                                    (complete-path* path)))
    (define rel-str (path->string rel))
    (when (or (absolute-path? rel)
              (string=? rel-str "")
              (string-prefix? rel-str ".."))
      (raise-user-error 'write-deb-md5sums! "~a"
                        f"path is outside deb root: {(clean-path-string path)}")
    ) ; end when unsafe relative path
    rel-str
  ) ; end begin deb-relative-path
) ; end define deb-relative-path

(define (md5-file-hex path)
  (call-with-input-file path
    (lambda (in)
      (bytes->string/utf-8 (md5 in))
    ) ; end lambda in
  ) ; end call-with-input-file
) ; end define md5-file-hex

(define (deb-md5sum-lines deb-root)
  (begin
    (define lines '())
    (define (walk path)
      (begin
        (define type (file-or-directory-type path))
        (match type
          ['directory
           (for ([child (in-list (sort (directory-list path #:build? #t)
                                       string<?
                                       #:key path->string))])
             (walk child)
           ) ; end for child
          ]
          ['file
           (define rel (deb-relative-path deb-root path))
           (set! lines (cons f"{(md5-file-hex path)}  {rel}" lines))
          ]
          ['link
           (void)]
          [other
           (raise-user-error 'write-deb-md5sums! "~a"
                             f"unsupported staged file type {other}: {(clean-path-string path)}")]
        ) ; end match type
      ) ; end begin walk
    ) ; end define walk
    (for ([child (in-list (sort (directory-list deb-root #:build? #t)
                                string<?
                                #:key path->string))]
          #:unless (equal? (file-name-from-path child) (string->path "DEBIAN")))
      (walk child)
    ) ; end for root child
    (sort lines string<?)
  ) ; end begin deb-md5sum-lines
) ; end define deb-md5sum-lines

(define (write-deb-md5sums! deb-root)
  (begin
    (define md5-path (build-path deb-root "DEBIAN" "md5sums"))
    (define lines (deb-md5sum-lines deb-root))
    (write-text-file! md5-path
                      (string-append (string-join lines "\n") "\n"))
    (assert-nonempty-file 'write-deb-md5sums! md5-path)
  ) ; end begin write-deb-md5sums!
) ; end define write-deb-md5sums!

(define (validate-deb! c deb-path)
  (begin
    (assert-nonempty-file 'validate-deb! deb-path)
    (define members
      (string-split (capture! 'validate-deb! (cfg-ar-bin c) (list "t" (clean-path-string deb-path)))
                    "\n"
                    #:trim? #t)
    ) ; end define members
    (define expected '("debian-binary" "control.tar.xz" "data.tar.xz"))
    (define members-text (string-join members ", "))
    (unless (equal? members expected)
      (raise-user-error 'validate-deb! "~a"
                        f"unexpected .deb archive members: {members-text}")
    ) ; end unless members expected
    (println/flush f"Validated .deb: {(clean-path-string deb-path)}")
  ) ; end begin validate-deb!
) ; end define validate-deb!

(define (apt-deb-name c)
  f"{(cfg-package-name c)}_{(cfg-formula-version c)}-{(cfg-release c)}_{(cfg-deb-arch c)}.deb")

(define (apt-deb-path c)
  (build-path (cfg-artifact-dir c) (apt-deb-name c)))

(define (build-apt! c)
  (begin
    (define install-root (cfg-install-root c))
    (define deb-root (build-path (cfg-work-dir c) "apt-root"))
    (define deb-path (apt-deb-path c))
    (println/flush f"APT package: {(clean-path-string deb-path)}")
    (unless (cfg-dry-run? c)
      (make-directory* (cfg-artifact-dir c))
      (assert-directory 'build-apt! (prefix-install-path install-root (cfg-prefix c)))
      (clear-managed-dir! 'build-apt! deb-root)
      (copy-directory/files install-root deb-root)
      (write-deb-control! c deb-root)
      (write-deb-md5sums! deb-root)
    ) ; end unless dry-run prepare deb root
    (if (use-dpkg-deb? c)
        (run! 'build-apt!
              (cfg-dpkg-deb-bin c)
              (list "--root-owner-group" "--build" (clean-path-string deb-root) (clean-path-string deb-path))
              #:dry-run? (cfg-dry-run? c))
        (build-deb-with-ar! c deb-root deb-path)
    ) ; end if deb backend
    (unless (cfg-dry-run? c)
      (validate-deb! c deb-path)
    ) ; end unless dry-run validate deb
  ) ; end begin build-apt!
) ; end define build-apt!

(define (use-dpkg-deb? c)
  (match (cfg-deb-backend c)
    ["dpkg-deb" #t]
    ["ar" #f]
    ["auto" (and (find-executable-path (cfg-dpkg-deb-bin c)) #t)]
    [other (raise-user-error 'build-apt! "~a" f"unknown --deb-backend: {other}")]))

(define (build-deb-with-ar! c deb-root deb-path)
  (begin
    (define deb-work (build-path (cfg-work-dir c) "deb-parts"))
    (define debian-binary (build-path deb-work "debian-binary"))
    (define control-tar (build-path deb-work "control.tar"))
    (define data-tar (build-path deb-work "data.tar"))
    (define control-tar-xz (build-path deb-work "control.tar.xz"))
    (define data-tar-xz (build-path deb-work "data.tar.xz"))
    (unless (cfg-dry-run? c)
      (assert-executable 'build-deb-with-ar! (cfg-ar-bin c))
      (assert-executable 'build-deb-with-ar! (cfg-tar-bin c))
      (assert-executable 'build-deb-with-ar! (cfg-xz-bin c))
      (reset-managed-dir! 'build-deb-with-ar! deb-work)
      (write-text-file! debian-binary "2.0\n")
      (when (file-exists? deb-path)
        (delete-file deb-path)
      ) ; end when old deb exists
    ) ; end unless dry-run prepare deb fallback
    (run! 'build-deb-with-ar!
          (cfg-tar-bin c)
          (list "--format=ustar" "--uid" "0" "--gid" "0" "--uname" "root" "--gname" "root"
                "-C" (clean-path-string (build-path deb-root "DEBIAN"))
                "-cf" (clean-path-string control-tar)
                "control")
          #:dry-run? (cfg-dry-run? c))
    (run! 'build-deb-with-ar!
          (cfg-xz-bin c)
          (list "-z" "-f" "-9" (clean-path-string control-tar))
          #:dry-run? (cfg-dry-run? c))
    (run! 'build-deb-with-ar!
          (cfg-tar-bin c)
          (list "--format=ustar" "--uid" "0" "--gid" "0" "--uname" "root" "--gname" "root"
                "--exclude" "./DEBIAN"
                "-C" (clean-path-string deb-root)
                "-cf" (clean-path-string data-tar)
                ".")
          #:dry-run? (cfg-dry-run? c))
    (run! 'build-deb-with-ar!
          (cfg-xz-bin c)
          (list "-z" "-f" "-9" (clean-path-string data-tar))
          #:dry-run? (cfg-dry-run? c))
    (run! 'build-deb-with-ar!
          (cfg-ar-bin c)
          (list "-qSc" (clean-path-string deb-path)
                (clean-path-string debian-binary)
                (clean-path-string control-tar-xz)
                (clean-path-string data-tar-xz))
          #:dry-run? (cfg-dry-run? c))
  ) ; end begin build-deb-with-ar!
) ; end define build-deb-with-ar!

(define generated-deb-repo-notice-marker
  "GENERATED DEB PACKAGING METADATA - DO NOT EDIT IN deb-racket.")

(define (deb-repo-readme-path c)
  (build-path (cfg-deb-repo-root c) "README.md"))

(define (deb-repo-gitignore-path c)
  (build-path (cfg-deb-repo-root c) ".gitignore"))

(define (deb-sources-dir c)
  (build-path (cfg-deb-repo-root c) "SOURCES"))

(define (deb-scripts-dir c)
  (build-path (cfg-deb-repo-root c) "scripts"))

(define (deb-definition-source-keep-path c)
  (build-path (deb-sources-dir c) ".gitkeep"))

(define (deb-script-path c name)
  (build-path (deb-scripts-dir c) name))

(define (deb-source-archive-name c)
  (brew-source-tgz-name c))

(define (deb-full-release release system [cache-mode package-default-cache-mode])
  (begin
    (validate-package-cache-mode 'deb-full-release cache-mode)
    ; system stays ahead of rank so the unified revision sorts above the legacy
    ; split-name revision {release}.{system} under dpkg comparison at the same
    ; release number; rank stays ahead of the mode word so cached (rank 2)
    ; outranks postinstall (rank 1) for the same release and system
    f"{release}.{system}.{(package-cache-mode-rank cache-mode)}.{cache-mode}"
  ) ; end begin deb-full-release
) ; end define deb-full-release

(define (deb-package-version c release system [cache-mode package-default-cache-mode])
  f"{(cfg-source-version c)}-{(deb-full-release release system cache-mode)}")

(define (deb-generated-package-name c [release (cfg-deb-release c)]
                                    [system (cfg-deb-system c)]
                                    [arch (cfg-deb-arch c)]
                                    [cache-mode package-default-cache-mode])
  f"{(cfg-package-name c)}_{(deb-package-version c release system cache-mode)}_{arch}.deb")

(define (deb-script-header name)
  f"#!/usr/bin/env bash
set -euo pipefail

# {generated-deb-repo-notice-marker}
# Generated entrypoint: {name}

")

(define (deb-repo-gitignore-content)
  ".DS_Store
*.tmp
*.swp
.*.swp
.commit
.build/
artifacts/
*.deb
")

(define (deb-readme-content c)
  f"# deb-racket

{generated-deb-repo-notice-marker}

This repository is the Debian package build-script repository generated by
`package-racket`. It is not an apt repository. Treat `SOURCES/`, `scripts/`,
`.github/workflows/`, `.gitignore`, and `README.md` as generated outputs.
Change `package-racket` and regenerate instead of hand-editing production
packaging files here.

The generated build script supports two cache modes and both build the same
`{(cfg-package-name c)}` package: `cached` (the default) embeds the system
compiled cache in the `.deb` payload; `postinstall` generates the system
compiled cache during package installation. The cache mode is encoded in the
package revision, and cached carries the higher revision rank so it wins
upgrades at the same release number. The previously published split-name
`{(cached-package-name (cfg-package-name c))}` package is migrated through
`Conflicts`/`Replaces`/`Provides` declarations.

## Layout

- `SOURCES/.gitkeep`: source placeholder; build scripts copy or download the
  stable source archive into their explicit work directory.
- `scripts/deb-common.sh`: shared safety checks and staging helpers.
- `scripts/build-deb.sh`: builds a binary `.deb` from the stable source archive.
- `scripts/verify-deb.sh`: validates `.deb` filename and metadata.
- `.github/workflows/build-deb.yml`: builds configured Debian targets with
  GitHub Actions and uploads release assets after every target succeeds.

## Regenerate

Run from `package-racket` to overwrite generated scripts:

```sh
racket package-racket.rkt \\
  --target deb-spec \\
  --deb-repo-config {(clean-path-string (cfg-deb-repo-config c))}
```

Run from `package-racket` to overwrite generated CI:

```sh
racket package-racket.rkt \\
  --target deb-ci \\
  --deb-repo-config {(clean-path-string (cfg-deb-repo-config c))} \\
  --deb-ci-config {(clean-path-string (cfg-deb-ci-config c))}
```

## Build

Build a `.deb` from the generated GitHub Release source URL:

```sh
scripts/build-deb.sh \\
  --artifact-dir /path/to/artifacts \\
  --work-dir /path/to/work \\
  --deb-system {(cfg-deb-system c)} \\
  --deb-release {(cfg-deb-release c)} \\
  --deb-arch {(cfg-deb-arch c)} \\
  --cache-mode cached \\
  --prefix /usr
```

Use a local source archive for offline or pinned local builds:

```sh
scripts/build-deb.sh \\
  --source-archive /path/to/{(deb-source-archive-name c)} \\
  --artifact-dir /path/to/artifacts \\
  --work-dir /path/to/work \\
  --deb-system {(cfg-deb-system c)} \\
  --deb-release {(cfg-deb-release c)} \\
  --deb-arch {(cfg-deb-arch c)} \\
  --cache-mode postinstall \\
  --prefix /usr
```

Supported Debian-family systems are `debian12`, `ubuntu2204`, and `ubuntu2404`. The package
revision is generated as `deb-release.deb-system.cache-rank.cache-mode`, so `{(cfg-deb-release c)}`
and `{(cfg-deb-system c)}` produce version `{(deb-package-version c (cfg-deb-release c) (cfg-deb-system c) "cached")}`
for the default cached mode and `{(deb-package-version c (cfg-deb-release c) (cfg-deb-system c) "postinstall")}`
for the postinstall mode.

Validate an existing `.deb`:

```sh
scripts/verify-deb.sh \\
  --deb /path/to/artifacts/{(deb-generated-package-name c)} \\
  --deb-system {(cfg-deb-system c)} \\
  --deb-release {(cfg-deb-release c)} \\
  --deb-arch {(cfg-deb-arch c)} \\
  --cache-mode cached
```
")

(define (deb-common-script-content c [source-sha256 (rpm-source-sha256/local c)])
  f"{(deb-script-header "deb-common.sh")}BASE_PACKAGE_NAME={(shell-single-quoted (cfg-package-name c))}
LEGACY_CACHED_PACKAGE_NAME={(shell-single-quoted (cached-package-name (cfg-package-name c)))}
PACKAGE_NAME=\"$BASE_PACKAGE_NAME\"
PACKAGE_VERSION={(shell-single-quoted (cfg-source-version c))}
PACKAGE_SOURCE_VERSION={(shell-single-quoted (cfg-source-version c))}
DEFAULT_DEB_SYSTEM={(shell-single-quoted (cfg-deb-system c))}
DEFAULT_DEB_RELEASE={(shell-single-quoted (cfg-deb-release c))}
DEFAULT_DEB_ARCH={(shell-single-quoted (cfg-deb-arch c))}
DEFAULT_PREFIX={(shell-single-quoted (cfg-prefix c))}
DEFAULT_CACHE_MODE=cached
SOURCE_ARCHIVE_NAME={(shell-single-quoted (deb-source-archive-name c))}
DEFAULT_SOURCE_URL={(shell-single-quoted (formula-source-url c))}
SOURCE_SHA256={(shell-single-quoted source-sha256)}
PACKAGE_SUMMARY={(shell-single-quoted (cfg-summary c))}
PACKAGE_MAINTAINER={(shell-single-quoted (cfg-maintainer c))}
PACKAGE_HOMEPAGE={(shell-single-quoted (cfg-url c))}

die() {{
  printf 'ERROR: %s\\n' \"$*\" >&2
  exit 1
}}

usage_error() {{
  die \"$1. Run with --help for usage.\"
}}

repo_root_from_script() {{
  local script_dir
  script_dir=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)
  CDPATH= cd -- \"$script_dir/..\" && pwd
}}

require_repo_root() {{
  local root=\"$1\"
  [ -d \"$root\" ] || die \"repository root does not exist: $root\"
  [ -f \"$root/scripts/deb-common.sh\" ] || die \"missing common script: $root/scripts/deb-common.sh\"
  [ -f \"$root/SOURCES/.gitkeep\" ] || die \"missing source placeholder: $root/SOURCES/.gitkeep\"
}}

require_file() {{
  [ -f \"$1\" ] || die \"file does not exist: $1\"
}}

require_nonempty_file() {{
  require_file \"$1\"
  [ -s \"$1\" ] || die \"file is empty: $1\"
}}

require_dir() {{
  [ -d \"$1\" ] || die \"directory does not exist: $1\"
}}

require_absolute_path() {{
  case \"$1\" in
    /*) ;;
    *) die \"$2 must be an absolute path: $1\" ;;
  esac
}}

require_exe() {{
  command -v \"$1\" >/dev/null 2>&1 || die \"executable not found in PATH: $1\"
}}

maybe_require_exe() {{
  local dry_run=\"$1\"
  local exe=\"$2\"
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would require executable: %s\\n' \"$exe\"
  else
    require_exe \"$exe\"
  fi
}}

run_cmd() {{
  local dry_run=\"$1\"
  shift
  printf '$'
  printf ' %q' \"$@\"
  printf '\\n'
  if [ \"$dry_run\" = 0 ]; then
    \"$@\"
  fi
}}

normalize_arch() {{
  case \"$1\" in
    amd64|x86_64|x64) printf 'amd64\\n' ;;
    arm64|aarch64) printf 'arm64\\n' ;;
    *) die \"deb arch must be amd64, x86_64, x64, arm64, or aarch64: $1\" ;;
  esac
}}

validate_deb_system() {{
  case \"$1\" in
    debian12|ubuntu2204|ubuntu2404) ;;
    *) die \"deb system must be debian12, ubuntu2204, or ubuntu2404: $1\" ;;
  esac
}}

validate_deb_release() {{
  local release=\"$1\"
  [ -n \"$release\" ] || die \"deb release is required\"
  case \"$release\" in
    *.*) die \"deb release must not contain . because system is appended separately: $release\" ;;
    [0-9]*) ;;
    *) die \"deb release must start with a digit: $release\" ;;
  esac
  case \"$release\" in
    *[!A-Za-z0-9_+~-]*) die \"deb release contains unsupported characters: $release\" ;;
  esac
}}

validate_cache_mode() {{
  case \"$1\" in
    postinstall|cached) ;;
    *) die \"cache mode must be postinstall or cached: $1\" ;;
  esac
}}

package_name_for_cache_mode() {{
  local mode=\"$1\"
  validate_cache_mode \"$mode\"
  printf '%s\\n' \"$BASE_PACKAGE_NAME\"
}}

cache_mode_rank() {{
  local mode=\"$1\"
  validate_cache_mode \"$mode\"
  case \"$mode\" in
    postinstall) printf '1\\n' ;;
    cached) printf '2\\n' ;;
  esac
}}

# system stays ahead of rank so the unified revision sorts above the legacy
# split-name revision release.system under dpkg comparison; rank stays ahead
# of the mode word so cached (rank 2) wins upgrades over postinstall (rank 1)
deb_full_release() {{
  local release=\"$1\"
  local system=\"$2\"
  local mode=\"${{3:-$DEFAULT_CACHE_MODE}}\"
  printf '%s.%s.%s.%s\\n' \"$release\" \"$system\" \"$(cache_mode_rank \"$mode\")\" \"$mode\"
}}

deb_package_version() {{
  local release=\"$1\"
  local system=\"$2\"
  local mode=\"${{3:-$DEFAULT_CACHE_MODE}}\"
  printf '%s-%s\\n' \"$PACKAGE_VERSION\" \"$(deb_full_release \"$release\" \"$system\" \"$mode\")\"
}}

deb_name_for_arch() {{
  local arch=\"$1\"
  local release=\"$2\"
  local system=\"$3\"
  local mode=\"${{4:-$DEFAULT_CACHE_MODE}}\"
  local package_name
  package_name=$(package_name_for_cache_mode \"$mode\")
  printf '%s_%s_%s.deb\\n' \"$package_name\" \"$(deb_package_version \"$release\" \"$system\" \"$mode\")\" \"$arch\"
}}

find_staged_config_dir() {{
  local stage_root=\"$1\"
  local prefix=\"$2\"
  local candidate
  for candidate in \"$stage_root/etc/racket\" \"$stage_root$prefix/etc/racket\"; do
    if [ -f \"$candidate/config.rktd\" ]; then
      printf '%s\\n' \"$candidate\"
      return
    fi
  done
  die \"could not find staged Racket config.rktd under $stage_root\"
}}

find_staged_racket() {{
  local stage_root=\"$1\"
  local prefix=\"$2\"
  local candidate
  for candidate in \"$stage_root$prefix/bin/racket\" \"$stage_root/bin/racket\"; do
    if [ -x \"$candidate\" ]; then
      printf '%s\\n' \"$candidate\"
      return
    fi
  done
  die \"could not find staged racket executable under $stage_root\"
}}

find_staged_collects_dir() {{
  local stage_root=\"$1\"
  local prefix=\"$2\"
  local candidate
  for candidate in \"$stage_root$prefix/share/racket/collects\" \"$stage_root/usr/share/racket/collects\"; do
    if [ -d \"$candidate\" ]; then
      printf '%s\\n' \"$candidate\"
      return
    fi
  done
  die \"could not find staged Racket collects under $stage_root\"
}}

require_staged_system_cache() {{
  local stage_root=\"$1\"
  local prefix=\"$2\"
  local cache_root=\"$stage_root/var/cache/racket/compiled\"
  local runtime_collects_dir=\"$prefix/share/racket/collects\"
  local runtime_pkgs_dir=\"$prefix/share/racket/pkgs\"
  local runtime_collects_cache=\"$cache_root/${{runtime_collects_dir#/}}\"
  local runtime_pkgs_cache=\"$cache_root/${{runtime_pkgs_dir#/}}\"
  if ! find \"$runtime_collects_cache\" -path '*/compiled/*.zo' -type f -print -quit 2>/dev/null | grep -q .; then
    die \"runtime-keyed staged system compiled cache is empty: $runtime_collects_cache\"
  fi
  if ! find \"$runtime_pkgs_cache\" -path '*/compiled/*.zo' -type f -print -quit 2>/dev/null | grep -q .; then
    die \"runtime-keyed staged package compiled cache is empty: $runtime_pkgs_cache\"
  fi
  require_staged_cache_deps_runtime_keyed \"$cache_root\" \"$stage_root\"
}}

require_staged_cache_deps_runtime_keyed() {{
  local cache_root=\"$1\"
  local stage_root=\"$2\"
  if grep -RFl --include '*.dep' \"$stage_root\" \"$cache_root\" 2>/dev/null | grep -q .; then
    die \"staged compiled cache dependency metadata contains buildroot paths: $cache_root\"
  fi
}}

escape_config_sed_pattern() {{
  printf '%s\\n' \"$1\" | sed 's/[][\\\\.^$*|]/\\\\&/g'
}}

escape_config_sed_replacement() {{
  printf '%s\\n' \"$1\" | sed 's/[\\\\&|]/\\\\&/g'
}}

replace_config_value() {{
  local config_file=\"$1\"
  local key=\"$2\"
  local from=\"$3\"
  local to=\"$4\"
  local required=\"${{5:-optional}}\"
  local needle replacement escaped_needle escaped_replacement tmp_file
  needle=\"($key . \\\"$from\\\")\"
  replacement=\"($key . \\\"$to\\\")\"
  if ! grep -F \"$needle\" \"$config_file\" >/dev/null; then
    if [ \"$required\" = required ]; then
      die \"config does not contain expected $key value $from: $config_file\"
    fi
    return 0
  fi
  escaped_needle=$(escape_config_sed_pattern \"$needle\")
  escaped_replacement=$(escape_config_sed_replacement \"$replacement\")
  tmp_file=\"$config_file.package-racket-rewrite.$$\"
  sed \"s|$escaped_needle|$escaped_replacement|g\" \"$config_file\" > \"$tmp_file\" || {{ rm -f \"$tmp_file\"; return 1; }}
  mv \"$tmp_file\" \"$config_file\"
}}

write_staged_config() {{
  local config_file=\"$1\"
  local stage_root=\"$2\"
  local prefix=\"$3\"
  local runtime_cache_root=\"$4\"
  local staged_cache_root=\"$5\"
  replace_config_value \"$config_file\" compiled-file-system-cache-root \"$runtime_cache_root\" \"$staged_cache_root\" required
  replace_config_value \"$config_file\" share-dir \"$prefix/share/racket\" \"$stage_root$prefix/share/racket\"
  replace_config_value \"$config_file\" pkgs-dir \"$prefix/share/racket/pkgs\" \"$stage_root$prefix/share/racket/pkgs\"
  replace_config_value \"$config_file\" doc-dir \"$prefix/share/doc/racket\" \"$stage_root$prefix/share/doc/racket\"
  replace_config_value \"$config_file\" lib-dir \"$prefix/lib/racket\" \"$stage_root$prefix/lib/racket\"
  replace_config_value \"$config_file\" include-dir \"$prefix/include/racket\" \"$stage_root$prefix/include/racket\"
  replace_config_value \"$config_file\" bin-dir \"$prefix/bin\" \"$stage_root$prefix/bin\"
  replace_config_value \"$config_file\" apps-dir \"$prefix/share/applications\" \"$stage_root$prefix/share/applications\"
  replace_config_value \"$config_file\" man-dir \"$prefix/share/man\" \"$stage_root$prefix/share/man\"
}}

move_staged_cache_tree() {{
  local cache_root=\"$1\"
  local from_source=\"$2\"
  local to_source=\"$3\"
  local from=\"$cache_root/${{from_source#/}}\"
  local to=\"$cache_root/${{to_source#/}}\"
  [ -e \"$from\" ] || return 0
  [ \"$from\" = \"$to\" ] && return 0
  mkdir -p \"$(dirname \"$to\")\"
  if [ -e \"$to\" ]; then
    cp -a \"$from\"/. \"$to\"/
    rm -rf \"$from\"
  else
    mv \"$from\" \"$to\"
  fi
}}

rewrite_text_file() {{
  local path=\"$1\"
  local from=\"$2\"
  local to=\"$3\"
  local escaped_from escaped_to tmp_file
  escaped_from=$(escape_config_sed_pattern \"$from\")
  escaped_to=$(escape_config_sed_replacement \"$to\")
  tmp_file=\"$path.package-racket-rewrite.$$\"
  sed \"s|$escaped_from|$escaped_to|g\" \"$path\" > \"$tmp_file\" || {{ rm -f \"$tmp_file\"; return 1; }}
  mv \"$tmp_file\" \"$path\"
}}

touch_cache_zos_after_deps() {{
  local cache_root=\"$1\"
  local dep_path dep_seconds max_dep_seconds touch_seconds
  max_dep_seconds=0
  [ -d \"$cache_root\" ] || return 0
  while IFS= read -r -d '' dep_path; do
    dep_seconds=$(stat -c %Y \"$dep_path\")
    if [ \"$dep_seconds\" -gt \"$max_dep_seconds\" ]; then
      max_dep_seconds=\"$dep_seconds\"
    fi
  done < <(find \"$cache_root\" -type f -name '*.dep' -print0)
  [ \"$max_dep_seconds\" -gt 0 ] || return 0
  touch_seconds=$((max_dep_seconds + 1))
  find \"$cache_root\" -type f -name '*.zo' -exec touch -d \"@$touch_seconds\" {{}} +
}}

rewrite_staged_cache_dep_paths() {{
  local cache_root=\"$1\"
  local stage_root=\"$2\"
  local prefix=\"$3\"
  local dep_path
  [ -d \"$cache_root\" ] || return 0
  while IFS= read -r -d '' dep_path; do
    rewrite_text_file \"$dep_path\" \"$stage_root$prefix\" \"$prefix\"
    rewrite_text_file \"$dep_path\" \"$stage_root/etc\" \"/etc\"
  done < <(find \"$cache_root\" -type f -name '*.dep' -print0)
  touch_cache_zos_after_deps \"$cache_root\"
}}

normalize_staged_system_cache() {{
  local stage_root=\"$1\"
  local prefix=\"$2\"
  local cache_root=\"$stage_root/var/cache/racket/compiled\"
  move_staged_cache_tree \"$cache_root\" \"$stage_root$prefix/share/racket/collects\" \"$prefix/share/racket/collects\"
  move_staged_cache_tree \"$cache_root\" \"$stage_root$prefix/share/racket/pkgs\" \"$prefix/share/racket/pkgs\"
  rewrite_staged_cache_dep_paths \"$cache_root\" \"$stage_root\" \"$prefix\"
  rm -f \"$stage_root/var/cache/racket/racket-compiled-cache.log\"
  find \"$cache_root\" -type d -empty -delete 2>/dev/null || true
}}

build_staged_system_cache() {{
  local stage_root=\"$1\"
  local prefix=\"$2\"
  local runtime_cache_root=\"/var/cache/racket/compiled\"
  local staged_cache_root=\"$stage_root$runtime_cache_root\"
  local config_dir config_file collects_dir racket_bin backup
  config_dir=$(find_staged_config_dir \"$stage_root\" \"$prefix\")
  config_file=\"$config_dir/config.rktd\"
  collects_dir=$(find_staged_collects_dir \"$stage_root\" \"$prefix\")
  racket_bin=$(find_staged_racket \"$stage_root\" \"$prefix\")
  backup=\"$config_file.package-racket-cache-backup\"
  cp \"$config_file\" \"$backup\"
  write_staged_config \"$config_file\" \"$stage_root\" \"$prefix\" \"$runtime_cache_root\" \"$staged_cache_root\"
  mkdir -p \"$staged_cache_root\"
  # Two passes: on a zo-stripped stage the first setup bootstraps from
  # source and its dep bookkeeping does not self-validate; the second pass
  # (same swapped-config environment, so it boots setup from the pass-1
  # cache) converges the cache so an installed system's later raco setup
  # no-ops.
  if ! \"$racket_bin\" -X \"$collects_dir\" -G \"$config_dir\" -N raco -l- raco setup --system --no-user --reset-cache -D --no-pkg-deps --no-launcher; then
    cp \"$backup\" \"$config_file\"
    rm -f \"$backup\"
    return 1
  fi
  if ! \"$racket_bin\" -X \"$collects_dir\" -G \"$config_dir\" -N raco -l- raco setup --system --no-user -D --no-pkg-deps --no-launcher; then
    cp \"$backup\" \"$config_file\"
    rm -f \"$backup\"
    return 1
  fi
  cp \"$backup\" \"$config_file\"
  rm -f \"$backup\"
  normalize_staged_system_cache \"$stage_root\" \"$prefix\"
  require_staged_system_cache \"$stage_root\" \"$prefix\"
}}

reset_output_dir() {{
  local dry_run=\"$1\"
  local path=\"$2\"
  require_absolute_path \"$path\" \"output directory\"
  if [ \"$path\" = / ]; then
    die \"refusing to reset / as output directory\"
  fi
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would reset output directory: %s\\n' \"$path\"
  else
    rm -rf \"$path\"
    mkdir -p \"$path\"
  fi
}}

validate_source_archive() {{
  local dry_run=\"$1\"
  local archive=\"$2\"
  local expected_root=\"racket-$PACKAGE_SOURCE_VERSION\"
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would validate source archive: %s\\n' \"$archive\"
    return
  fi
  require_nonempty_file \"$archive\"
  tar -tzf \"$archive\" \"$expected_root/src/configure\" >/dev/null \\
    || die \"source archive missing $expected_root/src/configure: $archive\"
  tar -tzf \"$archive\" \"$expected_root/collects/racket/main.rkt\" >/dev/null \\
    || die \"source archive missing $expected_root/collects/racket/main.rkt: $archive\"
}}

verify_source_sha256() {{
  local dry_run=\"$1\"
  local archive=\"$2\"
  if [ -z \"$SOURCE_SHA256\" ]; then
    printf 'No generated source sha256 is pinned; skipping source sha256 check.\\n'
    return
  fi
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would verify source sha256: %s\\n' \"$SOURCE_SHA256\"
    return
  fi
  local actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum \"$archive\" | cut -d ' ' -f 1)
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 \"$archive\" | cut -d ' ' -f 1)
  else
    die \"executable not found in PATH: sha256sum or shasum\"
  fi
  [ \"$actual\" = \"$SOURCE_SHA256\" ] \\
    || die \"source sha256 mismatch: expected $SOURCE_SHA256 but got $actual\"
}}

prepare_source_archive() {{
  local dry_run=\"$1\"
  local source_archive=\"$2\"
  local source_url=\"$3\"
  local dest=\"$4\"
  require_absolute_path \"$dest\" \"source archive destination\"
  if [ \"$dry_run\" = 0 ]; then
    mkdir -p \"$(dirname \"$dest\")\"
  fi
  if [ -n \"$source_archive\" ]; then
    require_nonempty_file \"$source_archive\"
    run_cmd \"$dry_run\" cp \"$source_archive\" \"$dest\"
  else
    [ -n \"$source_url\" ] || die \"source URL is empty\"
    maybe_require_exe \"$dry_run\" curl
    run_cmd \"$dry_run\" curl -fL --retry 3 --output \"$dest\" \"$source_url\"
  fi
  validate_source_archive \"$dry_run\" \"$dest\"
  verify_source_sha256 \"$dry_run\" \"$dest\"
}}
")

(define (deb-build-script-content c)
  f"{(deb-script-header "build-deb.sh")}SCRIPT_DIR=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)
source \"$SCRIPT_DIR/deb-common.sh\"

usage() {{
  cat <<'USAGE'
Usage: scripts/build-deb.sh --artifact-dir PATH --work-dir PATH --deb-system SYSTEM --deb-release RELEASE --deb-arch ARCH [options]

Build a binary .deb from a stable source archive. All mutable paths are named.

Options:
  --source-archive PATH  Local source archive to copy into the build work dir.
  --source-url URL       Source archive URL. Defaults to the generated release URL.
  --artifact-dir PATH    Directory that receives the final .deb.
  --work-dir PATH        Build work directory.
  --deb-system SYSTEM    debian12, ubuntu2204, or ubuntu2404.
  --deb-release RELEASE  Package revision base, for example 1. The system suffix is appended separately.
  --cache-mode MODE      postinstall or cached. Defaults to cached.
  --prefix PATH          Install prefix inside the package. Defaults to generated /usr.
  --deb-arch ARCH        amd64, x86_64, x64, arm64, or aarch64.
  --jobs N               Parallel jobs passed to make.
  --reuse-build          Package from the source tree an earlier run left in
                         the same --work-dir: keeps the compiled tree, so
                         configure and make find their outputs; only the
                         install root is rebuilt.
  --dry-run              Print checks and commands without writing outputs.
USAGE
}}

DRY_RUN=0
REUSE_BUILD=0
SOURCE_ARCHIVE=
SOURCE_URL=\"$DEFAULT_SOURCE_URL\"
SOURCE_URL_EXPLICIT=0
ARTIFACT_DIR=
WORK_DIR=
DEB_SYSTEM=
DEB_RELEASE=
DEB_ARCH=
JOBS=1
PREFIX=\"$DEFAULT_PREFIX\"
CACHE_MODE=\"$DEFAULT_CACHE_MODE\"

while [ $# -gt 0 ]; do
  case \"$1\" in
    --source-archive) [ $# -ge 2 ] || usage_error \"missing value for --source-archive\"; SOURCE_ARCHIVE=\"$2\"; shift 2 ;;
    --source-url) [ $# -ge 2 ] || usage_error \"missing value for --source-url\"; SOURCE_URL=\"$2\"; SOURCE_URL_EXPLICIT=1; shift 2 ;;
    --artifact-dir) [ $# -ge 2 ] || usage_error \"missing value for --artifact-dir\"; ARTIFACT_DIR=\"$2\"; shift 2 ;;
    --work-dir) [ $# -ge 2 ] || usage_error \"missing value for --work-dir\"; WORK_DIR=\"$2\"; shift 2 ;;
    --deb-system) [ $# -ge 2 ] || usage_error \"missing value for --deb-system\"; DEB_SYSTEM=\"$2\"; shift 2 ;;
    --deb-release) [ $# -ge 2 ] || usage_error \"missing value for --deb-release\"; DEB_RELEASE=\"$2\"; shift 2 ;;
    --cache-mode) [ $# -ge 2 ] || usage_error \"missing value for --cache-mode\"; CACHE_MODE=\"$2\"; shift 2 ;;
    --prefix) [ $# -ge 2 ] || usage_error \"missing value for --prefix\"; PREFIX=\"$2\"; shift 2 ;;
    --deb-arch) [ $# -ge 2 ] || usage_error \"missing value for --deb-arch\"; DEB_ARCH=\"$2\"; shift 2 ;;
    --jobs) [ $# -ge 2 ] || usage_error \"missing value for --jobs\"; JOBS=\"$2\"; shift 2 ;;
    --reuse-build) REUSE_BUILD=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --help) usage; exit 0 ;;
    *) usage_error \"unknown option: $1\" ;;
  esac
done

REPO_ROOT=$(repo_root_from_script)
require_repo_root \"$REPO_ROOT\"
[ -n \"$ARTIFACT_DIR\" ] || usage_error \"--artifact-dir is required\"
[ -n \"$WORK_DIR\" ] || usage_error \"--work-dir is required\"
[ -n \"$DEB_SYSTEM\" ] || usage_error \"--deb-system is required\"
[ -n \"$DEB_RELEASE\" ] || usage_error \"--deb-release is required\"
[ -n \"$DEB_ARCH\" ] || usage_error \"--deb-arch is required\"
validate_deb_system \"$DEB_SYSTEM\"
validate_deb_release \"$DEB_RELEASE\"
validate_cache_mode \"$CACHE_MODE\"
NORMALIZED_ARCH=$(normalize_arch \"$DEB_ARCH\")
PACKAGE_NAME=$(package_name_for_cache_mode \"$CACHE_MODE\")
if [ -n \"$SOURCE_ARCHIVE\" ] && [ \"$SOURCE_URL_EXPLICIT\" = 1 ]; then
  usage_error \"use either --source-archive or --source-url, not both\"
fi

maybe_require_exe \"$DRY_RUN\" tar
maybe_require_exe \"$DRY_RUN\" make
maybe_require_exe \"$DRY_RUN\" dpkg-deb

SOURCE_WORK=\"$WORK_DIR/source\"
SOURCE_PATH=\"$SOURCE_WORK/$SOURCE_ARCHIVE_NAME\"
EXTRACT_ROOT=\"$WORK_DIR/source-tree\"
STAGE_ROOT=\"$WORK_DIR/deb-root\"
DEBIAN_DIR=\"$STAGE_ROOT/DEBIAN\"
DEB_NAME=$(deb_name_for_arch \"$NORMALIZED_ARCH\" \"$DEB_RELEASE\" \"$DEB_SYSTEM\" \"$CACHE_MODE\")
DEB_VERSION=$(deb_package_version \"$DEB_RELEASE\" \"$DEB_SYSTEM\" \"$CACHE_MODE\")

printf 'Repository root: %s\\n' \"$REPO_ROOT\"
printf 'DEB system: %s\\n' \"$DEB_SYSTEM\"
printf 'DEB release: %s\\n' \"$DEB_RELEASE\"
printf 'DEB version: %s\\n' \"$DEB_VERSION\"
printf 'DEB cache mode: %s\\n' \"$CACHE_MODE\"
printf 'DEB package name: %s\\n' \"$PACKAGE_NAME\"
printf 'Source archive: %s\\n' \"${{SOURCE_ARCHIVE:-$SOURCE_URL}}\"
printf 'DEB output: %s\\n' \"$ARTIFACT_DIR/$DEB_NAME\"

# --reuse-build: the earlier build records its settings here and a reuse
# must match them, so a tree built for another prefix, system, arch or
# source is never packaged
REUSE_STAMP=\"$WORK_DIR/reuse-build.settings\"
REUSE_SETTINGS=\"system=$DEB_SYSTEM release=$DEB_RELEASE arch=$NORMALIZED_ARCH prefix=$PREFIX source=$(basename \"$SOURCE_PATH\")\"
if [ \"$DRY_RUN\" = 0 ]; then
  if [ \"$REUSE_BUILD\" = 1 ]; then
    [ -f \"$REUSE_STAMP\" ] || usage_error \"--reuse-build needs an earlier successful build in $WORK_DIR\"
    [ \"$(cat \"$REUSE_STAMP\")\" = \"$REUSE_SETTINGS\" ] || usage_error \"--reuse-build settings differ from the earlier build: $(cat \"$REUSE_STAMP\") vs $REUSE_SETTINGS\"
    [ -d \"$EXTRACT_ROOT\" ] || usage_error \"--reuse-build needs the source tree of an earlier build in $WORK_DIR\"
  else
    rm -f \"$REUSE_STAMP\"
    reset_output_dir 0 \"$SOURCE_WORK\"
    reset_output_dir 0 \"$EXTRACT_ROOT\"
  fi
  reset_output_dir 0 \"$STAGE_ROOT\"
fi
if [ \"$REUSE_BUILD\" = 0 ]; then
  prepare_source_archive \"$DRY_RUN\" \"$SOURCE_ARCHIVE\" \"$SOURCE_URL\" \"$SOURCE_PATH\"
fi

if [ \"$DRY_RUN\" = 1 ]; then
  printf 'Would extract source archive into: %s\\n' \"$EXTRACT_ROOT\"
  printf 'Would build install root: %s\\n' \"$STAGE_ROOT\"
  printf 'Would write Debian control metadata: %s\\n' \"$DEBIAN_DIR/control\"
  printf 'Would configure cache mode: %s\\n' \"$CACHE_MODE\"
  printf 'Would build DEB artifact: %s\\n' \"$ARTIFACT_DIR/$DEB_NAME\"
  exit 0
fi

if [ \"$REUSE_BUILD\" = 0 ]; then
  tar -xzf \"$SOURCE_PATH\" -C \"$EXTRACT_ROOT\"
fi
mapfile -t source_dirs < <(find \"$EXTRACT_ROOT\" -mindepth 1 -maxdepth 1 -type d | sort)
if [ \"${{#source_dirs[@]}}\" -ne 1 ]; then
  printf 'Expected exactly one extracted source directory, got %s\\n' \"${{#source_dirs[@]}}\" >&2
  printf '  %s\\n' \"${{source_dirs[@]}}\" >&2
  exit 1
fi
SOURCE_DIR=\"${{source_dirs[0]}}\"

# a second build on the same tree (--reuse-build) must not append the keys again
grep -q compiled-file-system-cache-root \"$SOURCE_DIR/etc/config.rktd\" || sed -i 's|))$|) (default-scope . \"installation\") (compiled-file-cache-roots . (user system)) (compiled-file-system-cache-root . \"/var/cache/racket/compiled\"))|' \"$SOURCE_DIR/etc/config.rktd\"
# /etc/racket is not under the install prefix, so the bundled self catalog
# needs an absolute path here (the source tree ships a brew-layout relative one)
sed -i 's|\"../../share/racket/self-catalog\"|\"'\"$PREFIX\"'/share/racket/self-catalog\"|' \"$SOURCE_DIR/etc/config.rktd\"
grep -F '/share/racket/self-catalog' \"$SOURCE_DIR/etc/config.rktd\" >/dev/null || die \"config lost the self catalog entry\"
cd \"$SOURCE_DIR/src\"
./configure \\
  --disable-debug \\
  --disable-dependency-tracking \\
  --enable-origtree=no \\
  --enable-sharezo \\
  --prefix=\"$PREFIX\" \\
  --sysconfdir=/etc \\
  --enable-useprefix
make -j\"$JOBS\"
make install DESTDIR=\"$STAGE_ROOT\"
cd \"$REPO_ROOT\"
find \"$STAGE_ROOT\" -type d -name compiled ! -path '*/info-domain/compiled' -prune -exec rm -rf {{}} +
if [ \"$CACHE_MODE\" = cached ]; then
  build_staged_system_cache \"$STAGE_ROOT\" \"$PREFIX\"
fi

if ! find \"$STAGE_ROOT\" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
  die \"staged package root is empty: $STAGE_ROOT\"
fi
mkdir -p \"$DEBIAN_DIR\"
# Bounded migration from the previously published split-name cached package:
# both cache modes now build $BASE_PACKAGE_NAME and take over the legacy name.
cat > \"$DEBIAN_DIR/control\" <<CONTROL
Package: $PACKAGE_NAME
Version: $DEB_VERSION
Section: devel
Priority: optional
Architecture: $NORMALIZED_ARCH
Maintainer: $PACKAGE_MAINTAINER
Homepage: $PACKAGE_HOMEPAGE
Conflicts: $LEGACY_CACHED_PACKAGE_NAME, racket, racket-common
Replaces: $LEGACY_CACHED_PACKAGE_NAME
Provides: $LEGACY_CACHED_PACKAGE_NAME (= $DEB_VERSION)
CONTROL
# arm64 Racket runs crypto+TLS on the in-tree rktcrypto engine and never
# loads OpenSSL, so the package declares no libssl dependency there.
RUNTIME_DEPENDS=\"libc6, libedit2, libffi8, libssl3, libsqlite3-0, zlib1g\"
if [ \"$NORMALIZED_ARCH\" = arm64 ]; then
  RUNTIME_DEPENDS=\"libc6, libedit2, libffi8, libsqlite3-0, zlib1g\"
fi
cat >> \"$DEBIAN_DIR/control\" <<CONTROL
Depends: $RUNTIME_DEPENDS
Description: $PACKAGE_SUMMARY
 Racket packaged from a stable source release archive.
CONTROL
if [ \"$CACHE_MODE\" = postinstall ]; then
cat > \"$DEBIAN_DIR/postinst\" <<'POSTINST'
#!/bin/sh
set -e
if [ \"$1\" = \"configure\" ]; then
  raco setup --system --no-user --reset-cache -D --no-pkg-deps --no-launcher
  compiled_cache_root=\"/var/cache/racket/compiled\"
  mkdir -p \"$compiled_cache_root\"
fi
exit 0
POSTINST
else
cat > \"$DEBIAN_DIR/postinst\" <<'POSTINST'
#!/bin/sh
set -e
exit 0
POSTINST
fi
chmod 755 \"$DEBIAN_DIR/postinst\"

if [ \"$CACHE_MODE\" = postinstall ]; then
cat > \"$DEBIAN_DIR/prerm\" <<'PRERM'
#!/bin/sh
set -e
if [ \"$1\" = \"remove\" ] || [ \"$1\" = \"deconfigure\" ]; then
  if command -v raco >/dev/null 2>&1; then
    raco setup --system --delete-cache || true
  fi
fi
exit 0
PRERM
else
cat > \"$DEBIAN_DIR/prerm\" <<'PRERM'
#!/bin/sh
set -e
exit 0
PRERM
fi
chmod 755 \"$DEBIAN_DIR/prerm\"
cat > \"$DEBIAN_DIR/postrm\" <<'POSTRM'
#!/bin/sh
set -e
if [ \"$1\" = \"remove\" ] || [ \"$1\" = \"purge\" ]; then
  rm -rf /var/cache/racket/compiled
fi
exit 0
POSTRM
chmod 755 \"$DEBIAN_DIR/postrm\"

(cd \"$STAGE_ROOT\" && find . -type f ! -path './DEBIAN/*' -print0 | sort -z | xargs -0 md5sum > DEBIAN/md5sums)
require_nonempty_file \"$DEBIAN_DIR/control\"
require_nonempty_file \"$DEBIAN_DIR/postinst\"
require_nonempty_file \"$DEBIAN_DIR/prerm\"
require_nonempty_file \"$DEBIAN_DIR/postrm\"
require_nonempty_file \"$DEBIAN_DIR/md5sums\"
mkdir -p \"$ARTIFACT_DIR\"
dpkg-deb --root-owner-group --build \"$STAGE_ROOT\" \"$ARTIFACT_DIR/$DEB_NAME\"
if [ \"$REUSE_BUILD\" = 0 ]; then
  printf '%s\\n' \"$REUSE_SETTINGS\" > \"$REUSE_STAMP\"
fi
\"$REPO_ROOT/scripts/verify-deb.sh\" --deb \"$ARTIFACT_DIR/$DEB_NAME\" --deb-system \"$DEB_SYSTEM\" --deb-release \"$DEB_RELEASE\" --deb-arch \"$NORMALIZED_ARCH\" --cache-mode \"$CACHE_MODE\"
printf 'DEB package: %s\\n' \"$ARTIFACT_DIR/$DEB_NAME\"
")

(define (deb-verify-script-content c)
  f"{(deb-script-header "verify-deb.sh")}SCRIPT_DIR=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)
source \"$SCRIPT_DIR/deb-common.sh\"

usage() {{
  cat <<'USAGE'
Usage: scripts/verify-deb.sh --deb PATH --deb-system SYSTEM --deb-release RELEASE --deb-arch ARCH [--cache-mode MODE] [--dry-run]

Validate .deb filename and metadata.
USAGE
}}

DRY_RUN=0
DEB_PATH=
DEB_SYSTEM=
DEB_RELEASE=
DEB_ARCH=
CACHE_MODE=\"$DEFAULT_CACHE_MODE\"

while [ $# -gt 0 ]; do
  case \"$1\" in
    --deb) [ $# -ge 2 ] || usage_error \"missing value for --deb\"; DEB_PATH=\"$2\"; shift 2 ;;
    --deb-system) [ $# -ge 2 ] || usage_error \"missing value for --deb-system\"; DEB_SYSTEM=\"$2\"; shift 2 ;;
    --deb-release) [ $# -ge 2 ] || usage_error \"missing value for --deb-release\"; DEB_RELEASE=\"$2\"; shift 2 ;;
    --deb-arch) [ $# -ge 2 ] || usage_error \"missing value for --deb-arch\"; DEB_ARCH=\"$2\"; shift 2 ;;
    --cache-mode) [ $# -ge 2 ] || usage_error \"missing value for --cache-mode\"; CACHE_MODE=\"$2\"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --help) usage; exit 0 ;;
    *) usage_error \"unknown option: $1\" ;;
  esac
done

REPO_ROOT=$(repo_root_from_script)
require_repo_root \"$REPO_ROOT\"
[ -n \"$DEB_PATH\" ] || usage_error \"--deb is required\"
[ -n \"$DEB_SYSTEM\" ] || usage_error \"--deb-system is required\"
[ -n \"$DEB_RELEASE\" ] || usage_error \"--deb-release is required\"
[ -n \"$DEB_ARCH\" ] || usage_error \"--deb-arch is required\"
validate_deb_system \"$DEB_SYSTEM\"
validate_deb_release \"$DEB_RELEASE\"
validate_cache_mode \"$CACHE_MODE\"
NORMALIZED_ARCH=$(normalize_arch \"$DEB_ARCH\")
PACKAGE_NAME=$(package_name_for_cache_mode \"$CACHE_MODE\")
DEB_VERSION=$(deb_package_version \"$DEB_RELEASE\" \"$DEB_SYSTEM\" \"$CACHE_MODE\")
EXPECTED_DEB=$(deb_name_for_arch \"$NORMALIZED_ARCH\" \"$DEB_RELEASE\" \"$DEB_SYSTEM\" \"$CACHE_MODE\")

if [ \"$DRY_RUN\" = 1 ]; then
  printf 'Would verify DEB: %s\\n' \"$DEB_PATH\"
  printf 'Would expect DEB basename: %s\\n' \"$EXPECTED_DEB\"
  printf 'Would expect DEB version: %s\\n' \"$DEB_VERSION\"
  printf 'Would expect DEB cache mode: %s\\n' \"$CACHE_MODE\"
  printf 'Would expect DEB package name: %s\\n' \"$PACKAGE_NAME\"
  exit 0
fi

require_exe dpkg-deb
require_exe tar
require_nonempty_file \"$DEB_PATH\"
[ \"$(basename \"$DEB_PATH\")\" = \"$EXPECTED_DEB\" ] || die \"DEB basename does not match expected $EXPECTED_DEB: $DEB_PATH\"

package=$(dpkg-deb --field \"$DEB_PATH\" Package)
version=$(dpkg-deb --field \"$DEB_PATH\" Version)
arch=$(dpkg-deb --field \"$DEB_PATH\" Architecture)
conflicts=$(dpkg-deb --field \"$DEB_PATH\" Conflicts)
replaces=$(dpkg-deb --field \"$DEB_PATH\" Replaces)
provides=$(dpkg-deb --field \"$DEB_PATH\" Provides)
[ \"$package\" = \"$PACKAGE_NAME\" ] || die \"DEB Package field mismatch: expected $PACKAGE_NAME got $package\"
[ \"$version\" = \"$DEB_VERSION\" ] || die \"DEB Version field mismatch: expected $DEB_VERSION got $version\"
[ \"$arch\" = \"$NORMALIZED_ARCH\" ] || die \"DEB Architecture field mismatch: expected $NORMALIZED_ARCH got $arch\"
[ \"$conflicts\" = \"$LEGACY_CACHED_PACKAGE_NAME, racket, racket-common\" ] || die \"DEB does not conflict with the legacy split-name cached package and the distribution racket: $conflicts\"
[ \"$replaces\" = \"$LEGACY_CACHED_PACKAGE_NAME\" ] || die \"DEB does not replace the legacy split-name cached package: $replaces\"
[ \"$provides\" = \"$LEGACY_CACHED_PACKAGE_NAME (= $DEB_VERSION)\" ] || die \"DEB does not provide the legacy split-name cached package: $provides\"
contents=$(dpkg-deb --contents \"$DEB_PATH\")
control_files=$(dpkg-deb --ctrl-tarfile \"$DEB_PATH\" | tar -tf -)
if printf '%s\\n' \"$contents\" | grep -E '(^|[[:space:]])\\./var/cache/racket/racket-compiled-cache[.]log$' >/dev/null; then
  die \"DEB payload unexpectedly includes racket compiled cache debug log\"
fi
for script in ./postinst ./prerm ./postrm; do
  printf '%s\\n' \"$control_files\" | grep -Fx \"$script\" >/dev/null \\
    || die \"DEB control archive missing $script\"
done
postinst_content=$(dpkg-deb --ctrl-tarfile \"$DEB_PATH\" | tar -xOf - ./postinst)
if [ \"$CACHE_MODE\" = postinstall ]; then
  printf '%s\\n' \"$postinst_content\" | grep -F 'raco setup --system --no-user --reset-cache -D --no-pkg-deps --no-launcher' >/dev/null \\
    || die \"DEB postinst does not build the system compiled cache\"
  if printf '%s\\n' \"$contents\" | grep -E '(^|[[:space:]])\\./var/cache/racket/compiled/.+[.]zo$' >/dev/null; then
    die \"postinstall DEB payload unexpectedly includes system compiled cache .zo files\"
  fi
else
  if printf '%s\\n' \"$postinst_content\" | grep -F 'raco setup --system --no-user --reset-cache -D --no-pkg-deps' >/dev/null; then
    die \"cached DEB postinst unexpectedly builds the system compiled cache\"
  fi
  printf '%s\\n' \"$contents\" | grep -E '(^|[[:space:]])\\./var/cache/racket/compiled/.+[.]zo$' >/dev/null \\
    || die \"cached DEB payload does not include system compiled cache .zo files\"
  runtime_collects_cache=\"./var/cache/racket/compiled/${{DEFAULT_PREFIX#/}}/share/racket/collects\"
  printf '%s\\n' \"$contents\" | grep -F \"$runtime_collects_cache/\" | grep -E '[.]zo$' >/dev/null \\
    || die \"cached DEB payload does not include runtime-keyed collects cache .zo files\"
  runtime_pkgs_cache=\"./var/cache/racket/compiled/${{DEFAULT_PREFIX#/}}/share/racket/pkgs\"
  printf '%s\\n' \"$contents\" | grep -F \"$runtime_pkgs_cache/\" | grep -E '[.]zo$' >/dev/null \\
    || die \"cached DEB payload does not include runtime-keyed package cache .zo files\"
fi
prerm_content=$(dpkg-deb --ctrl-tarfile \"$DEB_PATH\" | tar -xOf - ./prerm)
if [ \"$CACHE_MODE\" = postinstall ]; then
  printf '%s\\n' \"$prerm_content\" | grep -F 'raco setup --system --delete-cache' >/dev/null \\
    || die \"DEB prerm does not delete the system compiled cache\"
else
  if printf '%s\\n' \"$prerm_content\" | grep -F 'raco setup --system --delete-cache' >/dev/null; then
    die \"cached DEB prerm unexpectedly deletes the system compiled cache through raco\"
  fi
fi
postrm_content=$(dpkg-deb --ctrl-tarfile \"$DEB_PATH\" | tar -xOf - ./postrm)
printf '%s\\n' \"$postrm_content\" | grep -F 'rm -rf /var/cache/racket/compiled' >/dev/null \\
  || die \"DEB postrm does not purge the system compiled cache directory\"
printf 'Validated DEB: %s\\n' \"$DEB_PATH\"
")

(define (assert-deb-repo-root! c #:write? [write? #t])
  (begin
    (define root (cfg-deb-repo-root c))
    (assert-directory 'deb-repo root)
    (assert-directory 'deb-repo (build-path root ".git"))
    (when write?
      (assert-writable-directory 'deb-repo root)
    ) ; end when write check requested
  ) ; end begin assert-deb-repo-root!
) ; end define assert-deb-repo-root!

(define (validate-generated-deb-script! c name required-needles)
  (begin
    (define path (deb-script-path c name))
    (assert-nonempty-file 'validate-deb-spec-scaffold! path)
    (define content (file->string path))
    (define bits (file-or-directory-permissions path 'bits))
    (unless (not (zero? (bitwise-and bits #o111)))
      (raise-user-error 'validate-deb-spec-scaffold! "~a"
                        f"generated script is not executable: {(clean-path-string path)}")
    ) ; end unless executable bit present
    (for ([needle (in-list (cons "set -euo pipefail" required-needles))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-deb-spec-scaffold! "~a"
                          f"generated script {name} is missing: {needle}")
      ) ; end unless script content contains needle
    ) ; end for script needle
  ) ; end begin validate-generated-deb-script!
) ; end define validate-generated-deb-script!

(define (deb-spec-output-paths c)
  (list (deb-repo-gitignore-path c)
        (deb-definition-source-keep-path c)
        (deb-script-path c "deb-common.sh")
        (deb-script-path c "build-deb.sh")
        (deb-script-path c "verify-deb.sh")
        (deb-repo-readme-path c)))

(define (validate-deb-spec-scaffold! c)
  (begin
    (assert-nonempty-file 'validate-deb-spec-scaffold! (deb-repo-readme-path c))
    (assert-nonempty-file 'validate-deb-spec-scaffold! (deb-repo-gitignore-path c))
    (assert-file 'validate-deb-spec-scaffold! (deb-definition-source-keep-path c))
    (define readme-content (file->string (deb-repo-readme-path c)))
    (for ([needle (in-list (list "Debian package build-script repository"
                                 "not an apt repository"
                                 "scripts/build-deb.sh"
                                 "scripts/verify-deb.sh"))])
      (unless (string-contains? readme-content needle)
        (raise-user-error 'validate-deb-spec-scaffold! "~a"
                          f"generated README is missing: {needle}")
      ) ; end unless readme content contains needle
    ) ; end for readme needle
    (validate-generated-deb-script! c
	                                    "deb-common.sh"
	                                    '("prepare_source_archive"
	                                      "validate_source_archive"
	                                      "require_repo_root"
	                                      "validate_cache_mode"
		                                      "build_staged_system_cache"
		                                      "find_staged_collects_dir"
		                                      "write_staged_config"
		                                      "normalize_staged_system_cache"
		                                      "rewrite_staged_cache_dep_paths"
		                                      "touch_cache_zos_after_deps"
		                                      "grep -RFl --include '*.dep'"
		                                      "find \"$cache_root\" -type f -name '*.zo' -exec touch -d \"@$touch_seconds\""
		                                      "runtime-keyed staged system compiled cache"
		                                      "runtime-keyed staged package compiled cache"
		                                      "staged compiled cache dependency metadata contains buildroot paths"
		                                      "pkgs-dir"
		                                      "racket-compiled-cache.log"
		                                      "-X \"$collects_dir\" -G \"$config_dir\""
		                                      "raco setup --system --no-user --reset-cache -D --no-pkg-deps --no-launcher"
		                                      "raco setup --system --no-user -D --no-pkg-deps --no-launcher"
		                                      "replace_config_value"
		                                      "LEGACY_CACHED_PACKAGE_NAME="
		                                      "racket9-cached"
		                                      "cache_mode_rank"
		                                      "deb_name_for_arch"))
    (validate-generated-deb-script! c
                                    "build-deb.sh"
                                    '("Usage: scripts/build-deb.sh"
                                     "dpkg-deb --root-owner-group --build"
                                     "RUNTIME_DEPENDS=\"libc6, libedit2, libffi8, libssl3, libsqlite3-0, zlib1g\""
                                     "if [ \"$NORMALIZED_ARCH\" = arm64 ]; then\n  RUNTIME_DEPENDS=\"libc6, libedit2, libffi8, libsqlite3-0, zlib1g\""
                                     "Depends: $RUNTIME_DEPENDS"
	                                      "compiled-file-cache-roots"
	                                      "--enable-sharezo"
	                                      "find \"$STAGE_ROOT\" -type d -name compiled ! -path '*/info-domain/compiled'"
		                                      "--cache-mode"
		                                      "build_staged_system_cache"
		                                      "$DEBIAN_DIR/postinst"
	                                      "raco setup --system --no-user --reset-cache -D --no-pkg-deps --no-launcher"
	                                      "$DEBIAN_DIR/prerm"
	                                      "raco setup --system --delete-cache"
	                                      "Conflicts: $LEGACY_CACHED_PACKAGE_NAME, racket, racket-common"
	                                      "Replaces: $LEGACY_CACHED_PACKAGE_NAME"
	                                      "Provides: $LEGACY_CACHED_PACKAGE_NAME (= $DEB_VERSION)"
	                                      "$DEBIAN_DIR/postrm"
	                                      "rm -rf /var/cache/racket/compiled"
	                                     "--dry-run"))
    (validate-generated-deb-script! c
                                    "verify-deb.sh"
                                    '("dpkg-deb --field"
                                      "dpkg-deb --contents"
                                      "dpkg-deb --ctrl-tarfile"
	                                      "DEB control archive missing"
	                                      "DEB postinst does not build the system compiled cache"
	                                      "[ \"$conflicts\" = \"$LEGACY_CACHED_PACKAGE_NAME, racket, racket-common\" ]"
	                                      "DEB does not replace the legacy split-name cached package"
	                                      "DEB does not provide the legacy split-name cached package"
	                                      "DEB prerm does not delete the system compiled cache"
		                                      "cached DEB payload does not include system compiled cache"
			                                      "cached DEB payload does not include runtime-keyed collects cache"
			                                      "cached DEB payload does not include runtime-keyed package cache"
		                                      "racket compiled cache debug log"
	                                      "--cache-mode"
	                                      "--dry-run"))
  ) ; end begin validate-deb-spec-scaffold!
) ; end define validate-deb-spec-scaffold!

(define (write-deb-spec-scaffold! c)
  (begin
    (assert-deb-repo-root! c #:write? #t)
    (make-directory* (deb-sources-dir c))
    (make-directory* (deb-scripts-dir c))
    (define source-url (formula-source-url c))
    (define source-sha256
      (resolve-source-archive-sha256! 'write-deb-spec-scaffold!
                                      c
                                      source-url
                                      "DEB source archive"))
    (write-text-file! (deb-repo-gitignore-path c) (deb-repo-gitignore-content))
    (write-text-file! (deb-definition-source-keep-path c) "")
    (write-executable-text-file! (deb-script-path c "deb-common.sh")
                                 (deb-common-script-content c source-sha256))
    (write-executable-text-file! (deb-script-path c "build-deb.sh")
                                 (deb-build-script-content c))
    (write-executable-text-file! (deb-script-path c "verify-deb.sh")
                                 (deb-verify-script-content c))
    (write-text-file! (deb-repo-readme-path c) (deb-readme-content c))
    (validate-deb-spec-scaffold! c)
    (println/flush f"Generated DEB scaffold: {(clean-path-string (cfg-deb-repo-root c))}")
  ) ; end begin write-deb-spec-scaffold!
) ; end define write-deb-spec-scaffold!

(define (print-deb-spec-scaffold-dry-run! c)
  (begin
    (assert-deb-repo-root! c #:write? #f)
    (println/flush f"Would generate DEB scaffold in: {(clean-path-string (cfg-deb-repo-root c))}")
    (for ([path (in-list (deb-spec-output-paths c))])
      (println/flush f"Would generate DEB file: {(clean-path-string path)}")
    ) ; end for deb spec output path
  ) ; end begin print-deb-spec-scaffold-dry-run!
) ; end define print-deb-spec-scaffold-dry-run!

(define (build-deb-spec! c)
  (begin
    (println/flush f"DEB config: {(clean-path-string (cfg-deb-repo-config c))}")
    (println/flush f"DEB root: {(clean-path-string (cfg-deb-repo-root c))}")
    (println/flush f"DEB package: {(cfg-package-name c)}")
    (if (cfg-dry-run? c)
        (print-deb-spec-scaffold-dry-run! c)
        (write-deb-spec-scaffold! c))
  ) ; end begin build-deb-spec!
) ; end define build-deb-spec!

(define (rpm-source-archive-name c)
  (brew-source-tgz-name c))

(define (rpm-source-cache-path c source-url)
  (let-values ([(owner repo tag asset-name)
                (github-release-download-url-values 'rpm-source-cache-path source-url)])
    (build-path (cfg-work-dir c) "rpm-source" asset-name)
  ) ; end let-values rpm source cache path
)

(define (rpm-version c)
  (cfg-source-version c))

(define rpm-cache-modes
  '("cached" "postinstall"))

(define rpm-default-cache-mode
  "cached")

(define (validate-rpm-cache-mode who cache-mode)
  (unless (member cache-mode rpm-cache-modes)
    (raise-arguments-error who
                           "unsupported RPM cache mode"
                           "cache mode" cache-mode
                           "supported modes" rpm-cache-modes))
  cache-mode)

(define (rpm-cache-mode-rank cache-mode)
  (begin
    (validate-rpm-cache-mode 'rpm-cache-mode-rank cache-mode)
    (if (string=? cache-mode "cached") "2" "1")
  ) ; end begin rpm cache mode rank
)

(define (rpm-cache-mode-capability c cache-mode)
  (begin
    (validate-rpm-cache-mode 'rpm-cache-mode-capability cache-mode)
    f"{(cfg-package-name c)}(cache-mode-{cache-mode})"
  ) ; end begin rpm cache mode capability
)

(define (rpm-flavor-release c cache-mode)
  (begin
    (validate-rpm-cache-mode 'rpm-flavor-release cache-mode)
    f"{(cfg-rpm-release c)}.{(rpm-cache-mode-rank cache-mode)}.{cache-mode}.{(cfg-rpm-system c)}"
  ) ; end begin rpm flavor release
)

(define (rpm-release c [cache-mode rpm-default-cache-mode])
  (rpm-flavor-release c cache-mode))

(define (rpm-shared-directory-shell-pattern)
  (string-join rpm-shared-directories "|"))

(define (rpm-shared-directory-egrep-pattern)
  (string-join rpm-shared-directories "|"))

(define (rpm-source-sha256/local c)
  (let ([source-path (brew-output-tgz c)])
    (if (file-exists? source-path)
        (sha256-file source-path)
        "")
  ) ; end let source path
) ; end define rpm-source-sha256/local

;; bare package names only: each entry becomes a `Requires:` line and an
;; argument of the image's `dnf install`.
;; the spec's explicit runtime Requires (libedit is loaded with dlopen, so
;; rpm's ELF dependency generator does not find it); the dependency images
;; preinstall them so that installing the built RPM needs no repository
(define rpm-runtime-requires '("libedit"))

(define (rpm-spec-content c [source-url (formula-source-url c)]
                          [source-sha256 (rpm-source-sha256/local c)]
                          [cache-mode rpm-default-cache-mode])
  (begin
    (validate-rpm-cache-mode 'rpm-spec-content cache-mode)
    f"%global cache_mode {cache-mode}
Name: {(cfg-package-name c)}
Version: {(rpm-version c)}
%global package_system {(cfg-rpm-system c)}
%global package_release {(cfg-rpm-release c)}
Release: %{{package_release}}.{(rpm-cache-mode-rank cache-mode)}.{cache-mode}.%{{package_system}}
Summary: {(cfg-summary c)}
License: {(cfg-license c)}
URL: {(cfg-url c)}
Source0: {source-url}
BuildRequires: gcc
BuildRequires: libffi-devel
BuildRequires: make
BuildRequires: ncurses-devel
# aarch64 Racket runs crypto+TLS on the in-tree rktcrypto engine; only the
# other architectures still carry OpenSSL pending rktcrypto perf validation.
%ifnarch aarch64
BuildRequires: openssl-devel
%endif
BuildRequires: perl
BuildRequires: sqlite-devel
BuildRequires: zlib-devel
{(string-append* (for/list ([r (in-list rpm-runtime-requires)]) (string-append "Requires: " r "\n")))}# The distribution's own Racket packages install under the same
# /usr/share/racket tree; declare the conflict so that dnf reports it
# instead of a file-level clash (Fedora 41: racket-8.15 racket-minimal
# racket-collects racket-pkgs).
Conflicts: racket
Conflicts: racket-minimal
Conflicts: racket-collects
Conflicts: racket-pkgs
Provides: {(rpm-cache-mode-capability c cache-mode)} = %{{version}}-%{{release}}
# Bounded migration from the previously published split-name cached package.
Obsoletes: {(cached-package-name (cfg-package-name c))} < %{{version}}-%{{package_release}}
# Racket CS stores its boot image in the .rackboot ELF section. RPM debuginfo
# extraction removes that section on openEuler, so the package must keep debug
# data in the main executables.
%global debug_package %{{nil}}
%global __brp_compress %{{nil}}
%global package_prefix {(cfg-prefix c)}
%global immutable_cache_root %{{package_prefix}}/lib/racket/%{{version}}/compiled-cache
%global dynamic_cache_root /var/cache/racket/%{{version}}/compiled
%global source_sha256 {source-sha256}

%description
Racket packaged from a stable source release archive.

%prep
if [ -n \"%{{source_sha256}}\" ]; then
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum %{{SOURCE0}} | cut -d ' ' -f 1)
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 %{{SOURCE0}} | cut -d ' ' -f 1)
  else
    echo \"sha256 checker not found: sha256sum or shasum\" >&2
    exit 1
  fi
  if [ \"$actual\" != \"%{{source_sha256}}\" ]; then
    echo \"Source0 sha256 mismatch: expected %{{source_sha256}} but got $actual\" >&2
    exit 1
  fi
fi
%setup -q -n racket-{(cfg-source-version c)}

%build
# a second %build on the same tree (build-rpm.sh --reuse-build) must not
# append the keys again
grep -q compiled-file-system-cache-root etc/config.rktd || sed -i 's|))$|) (default-scope . \"installation\") (compiled-file-cache-roots . (user system \"%{{immutable_cache_root}}\")) (compiled-file-system-cache-root . \"%{{dynamic_cache_root}}\"))|' etc/config.rktd
sed -i 's|\"../../share/racket/self-catalog\"|\"%{{package_prefix}}/share/racket/self-catalog\"|' etc/config.rktd
grep -F '%{{package_prefix}}/share/racket/self-catalog' etc/config.rktd >/dev/null
cd src
./configure \\
  --disable-debug \\
  --disable-dependency-tracking \\
  --enable-origtree=no \\
  --enable-sharezo \\
  --prefix=%{{package_prefix}} \\
  --sysconfdir=%{{_sysconfdir}} \\
  --enable-useprefix
make %{{?_smp_mflags}}

%install
rm -rf %{{buildroot}}
cd src
make install DESTDIR=%{{buildroot}}
cd ..
find \"%{{buildroot}}\" -type d -name compiled ! -path '*/info-domain/compiled' -prune -exec rm -rf {{}} +
%if \"%{{cache_mode}}\" == \"cached\"
config_dir=\"%{{buildroot}}%{{_sysconfdir}}/racket\"
config_file=\"$config_dir/config.rktd\"
runtime_config_dir=\"%{{_sysconfdir}}/racket\"
runtime_cache_root=\"%{{immutable_cache_root}}\"
staged_cache_root=\"%{{buildroot}}$runtime_cache_root\"
racket_bin=\"%{{buildroot}}%{{package_prefix}}/bin/racket\"
runtime_share_dir=\"%{{package_prefix}}/share/racket\"
runtime_collects_dir=\"$runtime_share_dir/collects\"
runtime_lib_dir=\"%{{package_prefix}}/lib/racket\"
runtime_links=
setup_config_dir=
[ -f \"$config_file\" ] || {{ echo \"missing staged config: $config_file\" >&2; exit 1; }}
[ -x \"$racket_bin\" ] || {{ echo \"missing staged racket: $racket_bin\" >&2; exit 1; }}
[ -d \"%{{buildroot}}$runtime_collects_dir\" ] || {{ echo \"missing staged collects: %{{buildroot}}$runtime_collects_dir\" >&2; exit 1; }}
[ -d \"%{{buildroot}}$runtime_lib_dir\" ] || {{ echo \"missing staged Racket lib directory: %{{buildroot}}$runtime_lib_dir\" >&2; exit 1; }}
cleanup_runtime_links() {{
  if [ -n \"${{runtime_links:-}}\" ]; then
    printf '%s\\n' \"$runtime_links\" | while IFS= read -r runtime_link; do
      [ -n \"$runtime_link\" ] || continue
      [ -L \"$runtime_link\" ] && rm -f \"$runtime_link\"
    done
  fi
}}
cleanup_staging() {{
  if [ -n \"${{setup_config_dir:-}}\" ]; then
    rm -rf \"$setup_config_dir\"
    setup_config_dir=
  fi
  cleanup_runtime_links
}}
add_runtime_link() {{
  runtime_link_target=\"$1\"
  runtime_link_path=\"$2\"
  if [ -e \"$runtime_link_path\" ] || [ -L \"$runtime_link_path\" ]; then
    echo \"runtime staging link path already exists: $runtime_link_path\" >&2
    exit 1
  fi
  mkdir -p \"$(dirname \"$runtime_link_path\")\"
  ln -s \"$runtime_link_target\" \"$runtime_link_path\"
  runtime_links=\"$runtime_link_path
$runtime_links\"
}}
setup_config_dir=$(mktemp -d) || exit 1
[ -n \"$setup_config_dir\" ] || {{ echo \"mktemp returned an empty Racket setup config directory\" >&2; exit 1; }}
setup_config_file=\"$setup_config_dir/config.rktd\"
sed -E \\
  -e 's|compiled-file-system-cache-root . \"%{{dynamic_cache_root}}\"|compiled-file-system-cache-root . \"%{{immutable_cache_root}}\"|' \\
  -e 's/[[:space:]]*\\(compiled-file-cache-roots[[:space:]]+\\.[[:space:]]+\\([^)]*\\)\\)//' \\
  \"$config_file\" > \"$setup_config_file\"
if grep -F '(compiled-file-cache-roots .' \"$setup_config_file\" >/dev/null; then
  echo \"could not prepare isolated Racket setup config\" >&2
  exit 1
fi
grep -F '(compiled-file-system-cache-root . \"%{{immutable_cache_root}}\")' \"$setup_config_file\" >/dev/null || {{ echo \"isolated setup config did not select the immutable cache root\" >&2; exit 1; }}
# Reset the target before Racket starts so setup and its workers use the same root.
rm -rf \"$staged_cache_root\"
mkdir -p \"$staged_cache_root\"
trap cleanup_staging EXIT
add_runtime_link \"%{{buildroot}}$runtime_share_dir\" \"$runtime_share_dir\"
add_runtime_link \"%{{buildroot}}$runtime_lib_dir\" \"$runtime_lib_dir\"
add_runtime_link \"$config_dir\" \"$runtime_config_dir\"
if ! \"$racket_bin\" -U -R \"$runtime_cache_root\" -X \"$runtime_collects_dir\" -G \"$setup_config_dir\" -N raco -l- raco setup --no-user -D --no-pkg-deps --no-launcher; then
  exit 1
fi
if find \"%{{buildroot}}$runtime_share_dir\" -type d -name compiled ! -path '*/info-domain/compiled' -print -quit | grep -q .; then
  echo \"setup leaked compiled files into the staged runtime tree\" >&2
  exit 1
fi
cleanup_staging
trap - EXIT
move_cache_tree() {{
  from_source=\"$1\"
  to_source=\"$2\"
  from=\"$staged_cache_root/${{from_source#/}}\"
  to=\"$staged_cache_root/${{to_source#/}}\"
  [ -e \"$from\" ] || return 0
  [ \"$from\" = \"$to\" ] && return 0
  mkdir -p \"$(dirname \"$to\")\"
  if [ -e \"$to\" ]; then
    cp -a \"$from\"/. \"$to\"/
    rm -rf \"$from\"
  else
    mv \"$from\" \"$to\"
  fi
}}
runtime_collects_dir=\"%{{package_prefix}}/share/racket/collects\"
runtime_pkgs_dir=\"%{{package_prefix}}/share/racket/pkgs\"
move_cache_tree \"%{{buildroot}}$runtime_collects_dir\" \"$runtime_collects_dir\"
move_cache_tree \"%{{buildroot}}$runtime_pkgs_dir\" \"$runtime_pkgs_dir\"
rm -f \"%{{buildroot}}%{{package_prefix}}/lib/racket/%{{version}}/racket-compiled-cache.log\"
find \"$staged_cache_root\" -type d -empty -delete 2>/dev/null || :
runtime_collects_cache=\"$staged_cache_root/${{runtime_collects_dir#/}}\"
runtime_pkgs_cache=\"$staged_cache_root/${{runtime_pkgs_dir#/}}\"
find \"$runtime_collects_cache\" -path '*/compiled/*.zo' -type f -print -quit | grep -q . || {{ echo \"runtime-keyed staged system compiled cache is empty: $runtime_collects_cache\" >&2; exit 1; }}
find \"$runtime_pkgs_cache\" -path '*/compiled/*.zo' -type f -print -quit | grep -q . || {{ echo \"runtime-keyed staged package compiled cache is empty: $runtime_pkgs_cache\" >&2; exit 1; }}
%endif

manifest=\"%{{name}}.files\"
paths=\"%{{name}}.paths\"
: > \"$manifest\"
find \"%{{buildroot}}\" -mindepth 1 | sort > \"$paths\"
while IFS= read -r path; do
  rel=${{path#\"%{{buildroot}}\"}}
  [ -n \"$rel\" ] || continue
  case \"$rel\" in
    {(rpm-shared-directory-shell-pattern)}) continue ;;
  esac
  if [ -d \"$path\" ] && [ ! -L \"$path\" ]; then
    printf '%s %s\\n' '%%dir' \"$rel\" >> \"$manifest\"
  elif [ -f \"$path\" ] || [ -L \"$path\" ]; then
    case \"$rel\" in
      */share/racket/startup.pack)
        # regenerated by the raco setup in %%posttrans (the postinstall
        # flavour), so its size, digest and mtime legitimately differ
        # from the packaged file
        printf '%s %s\\n' '%%verify(not size md5 mtime)' \"$rel\" >> \"$manifest\" ;;
      *)
        printf '%s\\n' \"$rel\" >> \"$manifest\" ;;
    esac
  else
    printf 'unsupported staged file type: %s\\n' \"$path\" >&2
    exit 1
  fi
done < \"$paths\"
grep -Eq '^(%dir )?({(rpm-shared-directory-egrep-pattern)})$' \"$manifest\" && exit 1

%posttrans
rm -rf /var/cache/racket/compiled
rm -f /var/cache/racket/racket-compiled-cache.log
setup_config_dir=
empty_home=
cleanup_posttrans() {{
  if [ -n \"${{setup_config_dir:-}}\" ]; then
    rm -rf \"$setup_config_dir\"
    setup_config_dir=
  fi
  if [ -n \"${{empty_home:-}}\" ]; then
    rm -rf \"$empty_home\"
    empty_home=
  fi
}}
trap cleanup_posttrans EXIT
%if \"%{{cache_mode}}\" == \"postinstall\"
compiled_cache_root=\"%{{dynamic_cache_root}}\"
setup_config_source=\"%{{_sysconfdir}}/racket/config.rktd\"
setup_config_dir=$(mktemp -d) || exit 1
[ -n \"$setup_config_dir\" ] || {{ echo \"mktemp returned an empty Racket setup config directory\" >&2; exit 1; }}
setup_config_file=\"$setup_config_dir/config.rktd\"
sed -E 's/[[:space:]]*\\(compiled-file-cache-roots[[:space:]]+\\.[[:space:]]+\\([^)]*\\)\\)//' \"$setup_config_source\" > \"$setup_config_file\"
if grep -F '(compiled-file-cache-roots .' \"$setup_config_file\" >/dev/null; then
  echo \"could not prepare isolated Racket setup config\" >&2
  exit 1
fi
grep -F '(compiled-file-system-cache-root . \"%{{dynamic_cache_root}}\")' \"$setup_config_file\" >/dev/null || {{ echo \"isolated setup config did not select the dynamic cache root\" >&2; exit 1; }}
# Reset the target before Racket starts so setup and its workers use the same root.
rm -rf \"$compiled_cache_root\"
mkdir -p \"$compiled_cache_root\"
if ! %{{package_prefix}}/bin/racket -U -R \"$compiled_cache_root\" -X %{{package_prefix}}/share/racket/collects -G \"$setup_config_dir\" -N raco -l- raco setup --no-user -D --no-pkg-deps --no-launcher; then
  exit 1
fi
rm -rf \"$setup_config_dir\"
setup_config_dir=
rm -f \"/var/cache/racket/%{{version}}/racket-compiled-cache.log\"
%else
rm -rf \"%{{dynamic_cache_root}}\"
rm -f \"/var/cache/racket/%{{version}}/racket-compiled-cache.log\"
%endif
cleanup_posttrans
trap - EXIT
exit 0

%postun
if [ \"$1\" = \"0\" ]; then
  rm -rf /var/cache/racket/compiled
  rm -f /var/cache/racket/racket-compiled-cache.log
  rm -rf \"%{{dynamic_cache_root}}\"
  rm -f \"/var/cache/racket/%{{version}}/racket-compiled-cache.log\"
  rmdir \"/var/cache/racket/%{{version}}\" /var/cache/racket 2>/dev/null || :
fi
exit 0

%files -f %{{name}}.files
%defattr(-,root,root,-)
") ; end begin rpm spec content
) ; end define rpm-spec-content

(define (write-rpm-spec! c spec-path [source-url (formula-source-url c)]
                         [source-sha256 (resolve-rpm-source-sha256! c source-url)]
                         [cache-mode rpm-default-cache-mode])
  (begin
    (write-text-file! spec-path (rpm-spec-content c source-url source-sha256 cache-mode))
    (validate-rpm-spec! c spec-path source-url cache-mode)
  ) ; end begin write-rpm-spec!
) ; end define write-rpm-spec!

(define (validate-rpm-spec! c spec-path source-url [cache-mode rpm-default-cache-mode])
  (begin
    (validate-rpm-cache-mode 'validate-rpm-spec! cache-mode)
    (assert-nonempty-file 'validate-rpm-spec! spec-path)
    (define content (file->string spec-path))
    (for ([needle (in-list (list f"%global cache_mode {cache-mode}"
                                 f"Name: {(cfg-package-name c)}"
                                 f"Version: {(rpm-version c)}"
                                 f"%global package_system {(cfg-rpm-system c)}"
                                 f"%global package_release {(cfg-rpm-release c)}"
                                 f"Release: %{{package_release}}.{(rpm-cache-mode-rank cache-mode)}.{cache-mode}.%{{package_system}}"
                                 f"Source0: {source-url}"
                                 "BuildRequires: gcc"
                                 "BuildRequires: libffi-devel"
                                 "BuildRequires: make"
                                 "%ifnarch aarch64\nBuildRequires: openssl-devel\n%endif"
                                 "Requires: libedit"
                                 f"Provides: {(rpm-cache-mode-capability c cache-mode)} = %{{version}}-%{{release}}"
                                 f"Obsoletes: {(cached-package-name (cfg-package-name c))} < %{{version}}-%{{package_release}}"
                                 "%global __brp_compress %{nil}"
                                 "%global debug_package %{nil}"
                                 ".rackboot ELF section"
                                 "%global package_prefix"
                                 "%global immutable_cache_root %{package_prefix}/lib/racket/%{version}/compiled-cache"
                                 "%global dynamic_cache_root /var/cache/racket/%{version}/compiled"
                                 "%global source_sha256"
                                 "Source0 sha256 mismatch"
                                 "%setup -q -n racket-"
                                 "compiled-file-cache-roots . (user system \"%{immutable_cache_root}\")"
                                 "compiled-file-system-cache-root . \"%{dynamic_cache_root}\""
                                 "--enable-sharezo"
                                 "./configure"
                                 "make install DESTDIR=%{buildroot}"
                                 "find \"%{buildroot}\" -type d -name compiled ! -path '*/info-domain/compiled'"
                                 "missing staged collects"
                                 "runtime_config_dir=\"%{_sysconfdir}/racket\""
                                 "add_runtime_link"
                                 "runtime staging link path already exists"
                                 "-U -R \"$runtime_cache_root\" -X \"$runtime_collects_dir\" -G \"$setup_config_dir\" -N raco -l- raco setup"
                                 "--no-launcher"
                                 "runtime_pkgs_dir"
                                 "move_cache_tree"
                                 "runtime-keyed staged system compiled cache"
                                 "runtime-keyed staged package compiled cache"
                                 "racket-compiled-cache.log"
                                 "could not prepare isolated Racket setup config"
                                 "mktemp returned an empty Racket setup config directory"
                                 "isolated setup config did not select the immutable cache root"
                                 "isolated setup config did not select the dynamic cache root"
                                 "setup leaked compiled files into the staged runtime tree"
                                 "rm -rf \"$staged_cache_root\""
                                 "%posttrans"
                                 "cleanup_posttrans"
                                 "rm -rf \"$compiled_cache_root\""
                                 "%{package_prefix}/bin/racket -U -R \"$compiled_cache_root\" -X %{package_prefix}/share/racket/collects"
                                 "%postun"
                                 "if [ \"$1\" = \"0\" ]; then"
                                 "rm -rf \"%{dynamic_cache_root}\""
                                 "rmdir \"/var/cache/racket/%{version}\" /var/cache/racket"
                                 "printf '%s %s\\n' '%%dir' \"$rel\" >> \"$manifest\""
                                 "%files -f %{name}.files"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-rpm-spec! "~a"
                          f"generated RPM spec is missing: {needle}")
      ) ; end unless needle present
    ) ; end for needle
    (when (string-contains? content "printf '%%dir %s\\n'")
      (raise-user-error 'validate-rpm-spec!
                        "generated RPM spec must not put %dir in the printf format string")
    ) ; end when unsafe printf format
    (when (regexp-match? #px"(?m:^/usr$|^%dir /usr$)" content)
      (raise-user-error 'validate-rpm-spec!
                        "generated RPM spec must not claim the shared /usr directory")
    ) ; end when owns /usr
    ;; a conflict with our own names would break the cache-mode
    ;; migration; conflicts with the distribution's racket packages are
    ;; intended
    (for ([forbidden (in-list (list "AutoReqProv: no"
                                    f"Conflicts: {(cfg-package-name c)}"
                                    f"Conflicts: {(cached-package-name (cfg-package-name c))}"
                                    f"Provides: {(cached-package-name (cfg-package-name c))}"
                                    "%preun"
                                    "other_package="
                                    "rpm -q --quiet"
                                    "-R same"
                                    "setup_bootstrap_root="
                                    "--system"
                                    "--reset-cache"
                                    "--unsafe-delete-all"
                                    "config.rktd.package-racket-final"
                                    "compiled-file-system-cache-root . \"/var/cache/racket/compiled\""))])
      (when (string-contains? content forbidden)
        (raise-user-error 'validate-rpm-spec! "~a"
                          f"generated RPM spec contains obsolete contract: {forbidden}")
      ) ; end when forbidden contract present
    ) ; end for forbidden contract
  ) ; end begin validate-rpm-spec!
) ; end define validate-rpm-spec!

(define (validate-rpm! c rpm-path [cache-mode rpm-default-cache-mode])
  (begin
    (validate-rpm-cache-mode 'validate-rpm! cache-mode)
    (assert-nonempty-file 'validate-rpm! rpm-path)
    (define metadata
      (capture! 'validate-rpm! (cfg-rpm-bin c) (list "-qip" (clean-path-string rpm-path)))
    ) ; end define metadata
    (for ([needle (in-list (list f"Name        : {(cfg-package-name c)}"
                                 f"Version     : {(rpm-version c)}"
                                 f"Release     : {(rpm-release c cache-mode)}"
                                 f"Architecture: {(cfg-rpm-arch c)}"))])
      (unless (string-contains? metadata needle)
        (raise-user-error 'validate-rpm! "~a"
                          f"RPM metadata is missing: {needle}")
      ) ; end unless metadata contains needle
    ) ; end for needle
    (define scripts
      (capture! 'validate-rpm! (cfg-rpm-bin c) (list "-qp" "--scripts" (clean-path-string rpm-path)))
    ) ; end define scripts
    (for ([needle (in-list (list f"rm -rf \"/var/cache/racket/{(rpm-version c)}/compiled\""
                                 "if [ \"$1\" = \"0\" ]"))])
      (unless (string-contains? scripts needle)
        (raise-user-error 'validate-rpm! "~a"
                          f"RPM scriptlets are missing: {needle}")
      ) ; end unless scripts contains needle
    ) ; end for scriptlet needle
    (if (string=? cache-mode "postinstall")
        (unless (string-contains? scripts "raco setup")
          (raise-user-error 'validate-rpm! "postinstall RPM does not build the dynamic cache"))
        (when (string-contains? scripts "raco setup")
          (raise-user-error 'validate-rpm! "cached RPM unexpectedly builds the dynamic cache")))
    (when (or (string-contains? scripts "rpm -q --quiet")
              (string-contains? scripts "racket9-cached"))
      (raise-user-error 'validate-rpm! "RPM scriptlets retain cross-package lifecycle logic"))
    (println/flush f"Validated .rpm ({cache-mode}): {(clean-path-string rpm-path)}")
  ) ; end begin validate-rpm!
) ; end define validate-rpm!

(define (rpm-package-name c [cache-mode rpm-default-cache-mode])
  f"{(cfg-package-name c)}-{(rpm-version c)}-{(rpm-release c cache-mode)}.{(cfg-rpm-arch c)}.rpm")

(define (rpm-package-path c [cache-mode rpm-default-cache-mode])
  (build-path (cfg-artifact-dir c) (rpm-package-name c cache-mode)))

(define (rpm-build-root c [cache-mode #f])
  (if cache-mode
      (begin
        (validate-rpm-cache-mode 'rpm-build-root cache-mode)
        (build-path (cfg-work-dir c) "rpm" cache-mode))
      (build-path (cfg-work-dir c) "rpm")))

(define (rpm-build-source-path c rpm-root)
  (build-path rpm-root "SOURCES" (rpm-source-archive-name c)))

(define (prepare-rpm-build-root! c rpm-root)
  (begin
    (reset-managed-dir! 'build-rpm! rpm-root)
    (for ([dir (in-list '("BUILD" "BUILDROOT" "RPMS" "SOURCES" "SPECS" "SRPMS"))])
      (make-directory* (build-path rpm-root dir))
    ) ; end for rpmbuild dir
  ) ; end begin prepare rpm build root
)

(define (rpm-existing-source-archive c source-url)
  (let ([local-source (brew-output-tgz c)])
    (cond
      [(file-exists? local-source) local-source]
      [else
       (let ([cached-source (rpm-source-cache-path c source-url)])
         (and (file-exists? cached-source) cached-source)
       ) ; end let cached source
      ]
    ) ; end cond existing source archive
  ) ; end let local source archive
)

(define (validate-rpm-source-archive! c archive)
  (begin
    (assert-nonempty-file 'validate-rpm-source-archive! archive)
    (run! 'validate-rpm-source-archive!
          (cfg-tar-bin c)
          (list "-tzf"
                (clean-path-string archive)
                f"racket-{(rpm-version c)}/src/configure")
          #:dry-run? #f)
    (run! 'validate-rpm-source-archive!
          (cfg-tar-bin c)
          (list "-tzf"
                (clean-path-string archive)
                f"racket-{(rpm-version c)}/collects/racket/main.rkt")
          #:dry-run? #f)
  ) ; end begin validate rpm source archive
)

(define (prepare-rpm-source-archive! c dest source-url expected-sha256)
  (begin
    (define existing-source (rpm-existing-source-archive c source-url))
    (make-directory* (path-only dest))
    (cond
      [existing-source
       (copy-file existing-source dest #t)
       (println/flush f"RPM Source0 from local file: {(clean-path-string existing-source)}")]
      [else
       (println/flush f"Downloading RPM Source0: {source-url}")
       (download-https-url! 'build-rpm! source-url dest)]
    ) ; end cond local or downloaded source
    (assert-nonempty-file 'build-rpm! dest)
    (define actual-sha256 (sha256-file dest))
    (unless (string=? actual-sha256 expected-sha256)
      (raise-user-error 'build-rpm! "~a"
                        f"RPM Source0 sha256 mismatch: expected {expected-sha256} but got {actual-sha256}")
    ) ; end unless source sha256 matches
    (validate-rpm-source-archive! c dest)
    (println/flush f"Prepared RPM Source0: {(clean-path-string dest)}")
  ) ; end begin prepare rpm source archive
)

(define (rpm-path-list-summary paths)
  (if (null? paths)
      "<none>"
      (string-join (map clean-path-string paths) ", ")))

(define (copy-built-rpm! c rpm-root [cache-mode rpm-default-cache-mode])
  (begin
    (define rpms-dir (build-path rpm-root "RPMS"))
    (define expected-name (rpm-package-name c cache-mode))
    (define rpms
      (sort (find-files (lambda (p)
                          (and (file-exists? p)
                               (regexp-match? #rx"[.]rpm$" (path->string p)))
                        ) ; end lambda p
                        rpms-dir)
            path<?)
    ) ; end define rpms
    (define matches
      (filter (lambda (rpm)
                (equal? (file-name-from-path rpm) (string->path expected-name)))
              rpms))
    (unless (= (length matches) 1)
      (raise-user-error 'build-rpm! "~a"
                        f"expected exactly one rpmbuild output named {expected-name}; observed: {(rpm-path-list-summary rpms)}")
    ) ; end unless exactly one expected rpm
    (define dest (rpm-package-path c cache-mode))
    (copy-file (car matches) dest #t)
    (validate-rpm! c dest cache-mode)
    (println/flush f"RPM package: {(clean-path-string dest)}")
  ) ; end begin copy-built-rpm!
) ; end define copy-built-rpm!

(define (build-one-rpm! c cache-mode)
  (begin
    (validate-rpm-cache-mode 'build-one-rpm! cache-mode)
    (define rpm-root (rpm-build-root c cache-mode))
    (define sources-dir (build-path rpm-root "SOURCES"))
    (define specs-dir (build-path rpm-root "SPECS"))
    (define spec-path (build-path specs-dir f"{(cfg-package-name c)}-{cache-mode}.spec"))
    (define source-url (formula-source-url c))
    (define source-path (rpm-build-source-path c rpm-root))
    (define rpm-path (rpm-package-path c cache-mode))
    (println/flush f"RPM spec: {(clean-path-string spec-path)}")
    (println/flush f"RPM source archive: {source-url}")
    (println/flush f"RPM package: {(clean-path-string rpm-path)}")
    (unless (cfg-dry-run? c)
      (make-directory* (cfg-artifact-dir c))
      (assert-executable 'build-rpm! (cfg-rpmbuild-bin c))
      (assert-executable 'build-rpm! (cfg-rpm-bin c))
      (assert-executable 'build-rpm! (cfg-tar-bin c))
      (prepare-rpm-build-root! c rpm-root)
    ) ; end unless dry-run prepare rpm
    (define source-sha256
      (if (cfg-dry-run? c)
          "<dry-run: source sha256 not resolved>"
          (resolve-rpm-source-sha256! c source-url)))
    (if (cfg-dry-run? c)
        (begin
          (println/flush f"Would reset RPM build root: {(clean-path-string rpm-root)}")
          (println/flush f"Would write RPM spec: {(clean-path-string spec-path)}")
          (println/flush f"Would prepare RPM Source0: {(clean-path-string source-path)}")
        ) ; end begin dry-run rpm source
        (begin
          (write-rpm-spec! c spec-path source-url source-sha256 cache-mode)
          (prepare-rpm-source-archive! c source-path source-url source-sha256)
        ) ; end begin materialize rpm source
    ) ; end if dry-run write source
    (run! 'build-rpm!
          (cfg-rpmbuild-bin c)
          (list "-ba"
                "--target" (cfg-rpm-arch c)
                "--define" f"_topdir {(clean-path-string rpm-root)}"
                "--define" "_build_id_links none"
                "--define" "_sysconfdir /etc"
                "--define" f"package_prefix {(cfg-prefix c)}"
                "--define" f"package_system {(cfg-rpm-system c)}"
                "--define" f"package_release {(cfg-rpm-release c)}"
                "--define" f"_smp_mflags -j{(cfg-jobs c)}"
                (clean-path-string spec-path))
          #:dry-run? (cfg-dry-run? c))
    (if (cfg-dry-run? c)
        (println/flush f"Would copy RPM artifact to: {(clean-path-string rpm-path)}")
        (copy-built-rpm! c rpm-root cache-mode))
  ) ; end begin build one rpm
) ; end define build-one-rpm!

(define (build-rpm! c)
  (for ([cache-mode (in-list rpm-cache-modes)])
    (build-one-rpm! c cache-mode)
  ) ; end for rpm cache modes
) ; end define build-rpm!

(define rpm-repo-supported-arches
  '("x86_64" "aarch64"))

(define generated-rpm-repo-notice-marker
  "GENERATED RPM PACKAGING METADATA - DO NOT EDIT IN rpm-racket.")

(define generated-rpm-repository-notice-marker
  "GENERATED RPM REPOSITORY METADATA - DO NOT EDIT IN rpm-racket.")

(define (rpm-spec-dir c)
  (build-path (cfg-rpm-repo-root c) "SPECS"))

(define (rpm-sources-dir c)
  (build-path (cfg-rpm-repo-root c) "SOURCES"))

(define (rpm-scripts-dir c)
  (build-path (cfg-rpm-repo-root c) "scripts"))

(define (rpm-spec-file-name c cache-mode)
  (begin
    (validate-rpm-cache-mode 'rpm-spec-file-name cache-mode)
    f"{(cfg-package-name c)}-{cache-mode}.spec"
  ) ; end begin rpm spec file name
)

(define (rpm-definition-spec-path c [cache-mode rpm-default-cache-mode])
  (build-path (rpm-spec-dir c) (rpm-spec-file-name c cache-mode)))

(define (rpm-legacy-definition-spec-path c)
  (build-path (rpm-spec-dir c) f"{(cfg-package-name c)}.spec"))

(define (rpm-definition-source-keep-path c)
  (build-path (rpm-sources-dir c) ".gitkeep"))

(define (rpm-script-path c name)
  (build-path (rpm-scripts-dir c) name))

(define (rpm-repo-arch-root c [arch (cfg-rpm-arch c)]
                            [cache-mode rpm-default-cache-mode]
                            [system (cfg-rpm-system c)])
  (begin
    (validate-rpm-cache-mode 'rpm-repo-arch-root cache-mode)
    (assert-rpm-system system)
    (build-path (cfg-rpm-repo-root c) "repo" cache-mode system arch)
  ) ; end begin rpm repo arch root
)

(define (rpm-repo-packages-dir c [arch (cfg-rpm-arch c)]
                                [cache-mode rpm-default-cache-mode]
                                [system (cfg-rpm-system c)])
  (build-path (rpm-repo-arch-root c arch cache-mode system) "Packages"))

(define (rpm-repository-file-name c system)
  (begin
    (assert-rpm-system system)
    f"{(cfg-package-name c)}-{system}.repo"
  ) ; end begin rpm repository file name
)

(define (rpm-repository-file-path c [system (cfg-rpm-system c)])
  (build-path (cfg-rpm-repo-root c) (rpm-repository-file-name c system)))

(define (rpm-channel-baseurl c cache-mode [system (cfg-rpm-system c)])
  (begin
    (validate-rpm-cache-mode 'rpm-channel-baseurl cache-mode)
    (assert-rpm-system system)
    (define baseurl (string-trim (cfg-rpm-repo-baseurl c) "/" #:left? #f))
    (if (regexp-match? #px"/\\$basearch$" baseurl)
        (regexp-replace #px"/\\$basearch$"
                        baseurl
                        f"/{cache-mode}/{system}/$basearch")
        f"{baseurl}/{cache-mode}/{system}/$basearch")
  ) ; end begin rpm channel baseurl
)

(define (rpm-repository-content c [system (cfg-rpm-system c)])
  (assert-rpm-system system)
  f"# {generated-rpm-repository-notice-marker}
# Source of truth: package-racket

[{(cfg-rpm-repo-id c)}-{system}-cached]
name={(cfg-rpm-repo-name c)} ({system}, cached, default)
baseurl={(rpm-channel-baseurl c "cached" system)}
enabled={(if (cfg-rpm-repo-enabled? c) "1" "0")}
gpgcheck={(if (cfg-rpm-repo-gpgcheck? c) "1" "0")}

[{(cfg-rpm-repo-id c)}-{system}-postinstall]
name={(cfg-rpm-repo-name c)} ({system}, postinstall, optional)
baseurl={(rpm-channel-baseurl c "postinstall" system)}
enabled=0
gpgcheck={(if (cfg-rpm-repo-gpgcheck? c) "1" "0")}
")

(define (validate-rpm-repository-file! c system)
  (begin
    (assert-rpm-system system)
    (define path (rpm-repository-file-path c system))
    (assert-nonempty-file 'validate-rpm-repository-file! path)
    (define content (file->string path))
    (for ([needle (in-list (list generated-rpm-repository-notice-marker
                                 f"[{(cfg-rpm-repo-id c)}-{system}-cached]"
                                 f"baseurl={(rpm-channel-baseurl c "cached" system)}"
                                 f"enabled={(if (cfg-rpm-repo-enabled? c) "1" "0")}"
                                 f"[{(cfg-rpm-repo-id c)}-{system}-postinstall]"
                                 f"baseurl={(rpm-channel-baseurl c "postinstall" system)}"
                                 "enabled=0"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-rpm-repository-file! "~a"
                          f"generated RPM repository file is missing: {needle}"))
    ) ; end for repo file needle
  ) ; end begin validate rpm repository file
) ; end define validate-rpm-repository-file!

(define (rpm-repo-readme-path c)
  (build-path (cfg-rpm-repo-root c) "README.md"))

(define (rpm-repo-gitignore-path c)
  (build-path (cfg-rpm-repo-root c) ".gitignore"))

(define (rpm-spec-readme-content c)
  f"# rpm-racket

{generated-rpm-repo-notice-marker}

This repository is the generated RPM packaging and two-channel repository.
Treat `SPECS/`, `SOURCES/`, `scripts/`, `.github/workflows/`,
`{(cfg-package-name c)}-SYSTEM.repo`, and `README.md` as outputs from
`package-racket`; do not hand-edit them for production changes. The
`rpm-repo` target maintains system-isolated trees below `repo/cached/` and
`repo/postinstall/`.

Both cache modes use the RPM package name `{(cfg-package-name c)}`. `cached` is
the default channel and embeds a versioned immutable compiled cache;
`postinstall` is the optional channel and builds a versioned dynamic cache in
`%posttrans`. Their Release values are ordered and distinct:
`RELEASE.2.cached.SYSTEM` and `RELEASE.1.postinstall.SYSTEM`.
Both carry a bounded `Obsoletes: {(cached-package-name (cfg-package-name c))}`
rule so installations of the old split-name cached package migrate in one
transaction; no cross-name lifecycle checks remain in scriptlets.

## Layout

- `SPECS/{(rpm-spec-file-name c "cached")}`: concrete cached build definition.
- `SPECS/{(rpm-spec-file-name c "postinstall")}`: concrete postinstall build
  definition.
- `SOURCES/.gitkeep`: source placeholder; build scripts copy or download the
  stable source archive into their explicit work directory.
- `scripts/rpm-common.sh`: shared safety checks and staging helpers.
- `scripts/build-rpm.sh`: builds a binary RPM from the generated spec.
- `scripts/build-srpm.sh`: builds a source RPM from the same stable source
  archive.
- `scripts/verify-rpm.sh`: validates RPM name, metadata, arch, and payload
  ownership boundaries.
- `{(cfg-package-name c)}-SYSTEM.repo`: one client file per supported RPM
  system; each enables cached by default and leaves postinstall disabled.
- `repo/cached/SYSTEM/$basearch`: default cached metadata and packages.
- `repo/postinstall/SYSTEM/$basearch`: optional postinstall metadata and
  packages. System isolation prevents DNF from comparing incompatible distro
  builds as upgrade candidates.
- `.github/workflows/build-rpm.yml`: builds configured RPM targets with GitHub
  Actions, uploads immutable release assets, and deploys metadata-only channel
  repositories through GitHub Pages. Configure the repository's Pages source
  to `GitHub Actions` before the first deployment.

## Regenerate

Run from `package-racket` to overwrite the SPEC and scripts:

```sh
racket package-racket.rkt \\
  --target rpm-spec \\
  --prefix /usr \\
  --rpm-system {(cfg-rpm-system c)} \\
  --rpm-release {(cfg-rpm-release c)} \\
  --rpm-arch arm64 \\
  --rpm-repo-config {(clean-path-string (cfg-rpm-repo-config c))}
```

Run from `package-racket` to overwrite the generated RPM CI workflow:

```sh
racket package-racket.rkt \\
  --target rpm-ci \\
  --prefix /usr \\
  --rpm-repo-config {(clean-path-string (cfg-rpm-repo-config c))} \\
  --rpm-ci-config {(clean-path-string (cfg-rpm-ci-config c))}
```

On a supported Linux builder, build both flavors and update both repository
channels:

```sh
racket package-racket.rkt \\
  --target rpm \\
  --target rpm-repo \\
  --prefix /usr \\
  --rpm-system {(cfg-rpm-system c)} \\
  --rpm-release {(cfg-rpm-release c)} \\
  --rpm-arch arm64 \\
  --rpm-repo-config {(clean-path-string (cfg-rpm-repo-config c))}
```

## Build

Build a binary RPM on a target Linux host from the generated GitHub Release
source URL:

```sh
scripts/build-rpm.sh \\
  --artifact-dir /path/to/artifacts \\
  --work-dir /path/to/work \\
  --rpm-system {(cfg-rpm-system c)} \\
  --rpm-release {(cfg-rpm-release c)} \\
  --rpm-arch arm64 \\
  --cache-mode cached \\
  --prefix /usr
```

Use a local source archive for offline or pinned local builds:

```sh
scripts/build-rpm.sh \\
  --source-archive /path/to/{(brew-source-tgz-name c)} \\
  --artifact-dir /path/to/artifacts \\
  --work-dir /path/to/work \\
  --rpm-system {(cfg-rpm-system c)} \\
  --rpm-release {(cfg-rpm-release c)} \\
  --rpm-arch arm64 \\
  --cache-mode postinstall \\
  --prefix /usr
```

Supported RPM systems are `el9`, `fc40`, `fc41`, `fc43`, `fc44`,
`openeuler2203`, and `openeuler2403`. The generic `openeuler` value is
intentionally rejected for production artifacts. Common explicit target
examples:

```sh
--rpm-system el9 --rpm-release {(cfg-rpm-release c)} --rpm-arch x86_64
--rpm-system fc40 --rpm-release {(cfg-rpm-release c)} --rpm-arch x86_64
--rpm-system fc41 --rpm-release {(cfg-rpm-release c)} --rpm-arch x86_64
--rpm-system fc43 --rpm-release {(cfg-rpm-release c)} --rpm-arch x86_64
--rpm-system fc44 --rpm-release {(cfg-rpm-release c)} --rpm-arch x86_64
--rpm-system openeuler2203 --rpm-release {(cfg-rpm-release c)} --rpm-arch x86_64
--rpm-system openeuler2203 --rpm-release {(cfg-rpm-release c)} --rpm-arch arm64
--rpm-system openeuler2403 --rpm-release {(cfg-rpm-release c)} --rpm-arch x86_64
--rpm-system openeuler2403 --rpm-release {(cfg-rpm-release c)} --rpm-arch arm64
```

Build the matching SRPM from the generated GitHub Release source URL:

```sh
scripts/build-srpm.sh \\
  --artifact-dir /path/to/artifacts \\
  --work-dir /path/to/work \\
  --rpm-system {(cfg-rpm-system c)} \\
  --rpm-release {(cfg-rpm-release c)} \\
  --rpm-arch arm64 \\
  --cache-mode cached \\
  --prefix /usr
```

Use a local source archive for the matching SRPM:

```sh
scripts/build-srpm.sh \\
  --source-archive /path/to/{(brew-source-tgz-name c)} \\
  --artifact-dir /path/to/artifacts \\
  --work-dir /path/to/work \\
  --rpm-system {(cfg-rpm-system c)} \\
  --rpm-release {(cfg-rpm-release c)} \\
  --rpm-arch arm64 \\
  --cache-mode postinstall \\
  --prefix /usr
```

Validate an existing RPM:

```sh
scripts/verify-rpm.sh \\
  --rpm /path/to/artifacts/{(cfg-package-name c)}-{(rpm-version c)}-{(rpm-release c "cached")}.aarch64.rpm \\
  --rpm-system {(cfg-rpm-system c)} \\
  --rpm-release {(cfg-rpm-release c)} \\
  --rpm-arch arm64 \\
  --cache-mode cached
```

## Select a channel

Install only the matching `{(rpm-repository-file-name c (cfg-rpm-system c))}`
into `/etc/yum.repos.d/`. Exactly one channel should be enabled. This
one-shot command switches to the optional postinstall channel and converges the
installed package:

```sh
dnf --disablerepo={(cfg-rpm-repo-id c)}-{(cfg-rpm-system c)}-cached \\
    --enablerepo={(cfg-rpm-repo-id c)}-{(cfg-rpm-system c)}-postinstall \\
    --refresh distro-sync {(cfg-package-name c)}
```

For a persistent switch, reverse the two `enabled` values in the installed
repo file. Switch back by enabling cached, disabling postinstall, and running
the same `dnf --refresh distro-sync` command.

Inspect the installed identity and selected flavor:

```sh
rpm -q --qf '%{{NAME}} %{{VERSION}}-%{{RELEASE}}\\n' {(cfg-package-name c)}
rpm -q --provides {(cfg-package-name c)} | grep 'cache-mode-'
```
")

(define rpm-spec-gitignore-content
  ".DS_Store
*.tmp
*.swp
.*.swp
.commit
.build/
artifacts/
*.rpm
!repo/
!repo/**/
!repo/**/*.rpm
")

(define (rpm-script-header name)
  f"#!/usr/bin/env bash
set -euo pipefail

# {generated-rpm-repo-notice-marker}
# Generated entrypoint: {name}

")

(define (rpm-common-script-content c [source-sha256 (rpm-source-sha256/local c)])
  f"{(rpm-script-header "rpm-common.sh")}BASE_PACKAGE_NAME={(shell-single-quoted (cfg-package-name c))}
PACKAGE_NAME=\"$BASE_PACKAGE_NAME\"
PACKAGE_VERSION={(shell-single-quoted (rpm-version c))}
PACKAGE_SOURCE_VERSION={(shell-single-quoted (cfg-source-version c))}
DEFAULT_RPM_SYSTEM={(shell-single-quoted (cfg-rpm-system c))}
DEFAULT_RPM_RELEASE={(shell-single-quoted (cfg-rpm-release c))}
DEFAULT_PREFIX={(shell-single-quoted (cfg-prefix c))}
DEFAULT_CACHE_MODE=cached
SOURCE_ARCHIVE_NAME={(shell-single-quoted (rpm-source-archive-name c))}
DEFAULT_SOURCE_URL={(shell-single-quoted (formula-source-url c))}
SOURCE_SHA256={(shell-single-quoted source-sha256)}
die() {{
  printf 'ERROR: %s\\n' \"$*\" >&2
  exit 1
}}

usage_error() {{
  die \"$1. Run with --help for usage.\"
}}

repo_root_from_script() {{
  local script_dir
  script_dir=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)
  CDPATH= cd -- \"$script_dir/..\" && pwd
}}

require_repo_root() {{
  local root=\"$1\"
  [ -d \"$root\" ] || die \"repository root does not exist: $root\"
  [ -f \"$root/SPECS/{(rpm-spec-file-name c "cached")}\" ] || die \"missing spec file: $root/SPECS/{(rpm-spec-file-name c "cached")}\"
  [ -f \"$root/SPECS/{(rpm-spec-file-name c "postinstall")}\" ] || die \"missing spec file: $root/SPECS/{(rpm-spec-file-name c "postinstall")}\"
  [ -f \"$root/scripts/rpm-common.sh\" ] || die \"missing common script: $root/scripts/rpm-common.sh\"
}}

require_file() {{
  [ -f \"$1\" ] || die \"file does not exist: $1\"
}}

require_nonempty_file() {{
  require_file \"$1\"
  [ -s \"$1\" ] || die \"file is empty: $1\"
}}

require_dir() {{
  [ -d \"$1\" ] || die \"directory does not exist: $1\"
}}

require_nonempty_dir() {{
  require_dir \"$1\"
  if ! find \"$1\" -mindepth 1 -maxdepth 1 -print -quit | grep -q .; then
    die \"directory is empty: $1\"
  fi
}}

require_absolute_path() {{
  case \"$1\" in
    /*) ;;
    *) die \"$2 must be an absolute path: $1\" ;;
  esac
}}

require_exe() {{
  command -v \"$1\" >/dev/null 2>&1 || die \"executable not found in PATH: $1\"
}}

maybe_require_exe() {{
  local dry_run=\"$1\"
  local exe=\"$2\"
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would require executable: %s\\n' \"$exe\"
  else
    require_exe \"$exe\"
  fi
}}

run_cmd() {{
  local dry_run=\"$1\"
  shift
  printf '$'
  printf ' %q' \"$@\"
  printf '\\n'
  if [ \"$dry_run\" = 0 ]; then
    \"$@\"
  fi
}}

normalize_arch() {{
  case \"$1\" in
    x86_64|x64|amd64) printf 'x86_64\\n' ;;
    aarch64|arm64) printf 'aarch64\\n' ;;
    *) die \"rpm arch must be x86_64, amd64, x64, aarch64, or arm64: $1\" ;;
  esac
}}

validate_rpm_system() {{
  case \"$1\" in
    el9|fc40|fc41|fc43|fc44|openeuler2203|openeuler2403) ;;
    *) die \"rpm system must be el9, fc40, fc41, fc43, fc44, openeuler2203, or openeuler2403: $1\" ;;
  esac
}}

validate_rpm_release() {{
  local release=\"$1\"
  [ -n \"$release\" ] || die \"rpm release is required\"
  case \"$release\" in
    *.*) die \"rpm release must not contain . because system is appended separately: $release\" ;;
    [0-9]*) ;;
    *) die \"rpm release must start with a digit: $release\" ;;
  esac
  case \"$release\" in
    *[!A-Za-z0-9_+~-]*) die \"rpm release contains unsupported characters: $release\" ;;
  esac
}}

validate_cache_mode() {{
  case \"$1\" in
    postinstall|cached) ;;
    *) die \"cache mode must be postinstall or cached: $1\" ;;
  esac
}}

package_name_for_cache_mode() {{
  local mode=\"$1\"
  validate_cache_mode \"$mode\"
  printf '%s\\n' \"$BASE_PACKAGE_NAME\"
}}

cache_mode_rank() {{
  local mode=\"$1\"
  validate_cache_mode \"$mode\"
  case \"$mode\" in
    postinstall) printf '1\\n' ;;
    cached) printf '2\\n' ;;
  esac
}}

spec_name_for_cache_mode() {{
  local mode=\"$1\"
  validate_cache_mode \"$mode\"
  printf '%s-%s.spec\\n' \"$BASE_PACKAGE_NAME\" \"$mode\"
}}

rpm_full_release() {{
  local release=\"$1\"
  local system=\"$2\"
  local mode=\"${{3:-$DEFAULT_CACHE_MODE}}\"
  printf '%s.%s.%s.%s\\n' \"$release\" \"$(cache_mode_rank \"$mode\")\" \"$mode\" \"$system\"
}}

rpm_name_for_arch() {{
  local arch=\"$1\"
  local release=\"$2\"
  local system=\"$3\"
  local mode=\"${{4:-$DEFAULT_CACHE_MODE}}\"
  local package_name
  package_name=$(package_name_for_cache_mode \"$mode\")
  printf '%s-%s-%s.%s.rpm\\n' \"$package_name\" \"$PACKAGE_VERSION\" \"$(rpm_full_release \"$release\" \"$system\" \"$mode\")\" \"$arch\"
}}

srpm_name() {{
  local release=\"$1\"
  local system=\"$2\"
  local mode=\"${{3:-$DEFAULT_CACHE_MODE}}\"
  printf '%s-%s-%s.src.rpm\\n' \"$PACKAGE_NAME\" \"$PACKAGE_VERSION\" \"$(rpm_full_release \"$release\" \"$system\" \"$mode\")\"
}}

materialize_spec() {{
  local source_spec=\"$1\"
  local dest_spec=\"$2\"
  local mode=\"$3\"
  local release=\"$4\"
  local system=\"$5\"
  local prefix=\"$6\"
  validate_cache_mode \"$mode\"
  awk -v mode=\"$mode\" -v release=\"$release\" -v target_system=\"$system\" -v prefix=\"$prefix\" '
$1 == \"%global\" && $2 == \"cache_mode\" {{ print \"%global cache_mode \" mode; next }}
$1 == \"%global\" && $2 == \"package_release\" {{ print \"%global package_release \" release; next }}
$1 == \"%global\" && $2 == \"package_system\" {{ print \"%global package_system \" target_system; next }}
$1 == \"%global\" && $2 == \"package_prefix\" {{ print \"%global package_prefix \" prefix; next }}
{{ print }}
' \"$source_spec\" > \"$dest_spec\"
  grep -Fx \"%global cache_mode $mode\" \"$dest_spec\" >/dev/null || die \"failed to materialize cache mode in spec\"
  grep -Fx \"%global package_release $release\" \"$dest_spec\" >/dev/null || die \"failed to materialize release in spec\"
  grep -Fx \"%global package_system $system\" \"$dest_spec\" >/dev/null || die \"failed to materialize system in spec\"
  grep -Fx \"%global package_prefix $prefix\" \"$dest_spec\" >/dev/null || die \"failed to materialize prefix in spec\"
}}

reset_output_dir() {{
  local dry_run=\"$1\"
  local path=\"$2\"
  require_absolute_path \"$path\" \"output directory\"
  if [ \"$path\" = / ]; then
    die \"refusing to reset / as output directory\"
  fi
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would reset output directory: %s\\n' \"$path\"
  else
    rm -rf \"$path\"
    mkdir -p \"$path\"
  fi
}}

prepare_rpmbuild_tree() {{
  local dry_run=\"$1\"
  local rpm_root=\"$2\"
  reset_output_dir \"$dry_run\" \"$rpm_root\"
  if [ \"$dry_run\" = 0 ]; then
    mkdir -p \"$rpm_root/BUILD\" \"$rpm_root/BUILDROOT\" \"$rpm_root/RPMS\" \\
             \"$rpm_root/SOURCES\" \"$rpm_root/SPECS\" \"$rpm_root/SRPMS\"
  fi
}}

validate_source_archive() {{
  local dry_run=\"$1\"
  local archive=\"$2\"
  local expected_root=\"racket-$PACKAGE_SOURCE_VERSION\"
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would validate source archive: %s\\n' \"$archive\"
    return
  fi
  require_nonempty_file \"$archive\"
  tar -tzf \"$archive\" \"$expected_root/src/configure\" >/dev/null \\
    || die \"source archive missing $expected_root/src/configure: $archive\"
  tar -tzf \"$archive\" \"$expected_root/collects/racket/main.rkt\" >/dev/null \\
    || die \"source archive missing $expected_root/collects/racket/main.rkt: $archive\"
}}

verify_source_sha256() {{
  local dry_run=\"$1\"
  local archive=\"$2\"
  if [ -z \"$SOURCE_SHA256\" ]; then
    printf 'No generated source sha256 is pinned; skipping source sha256 check.\\n'
    return
  fi
  if [ \"$dry_run\" = 1 ]; then
    printf 'Would verify source sha256: %s\\n' \"$SOURCE_SHA256\"
    return
  fi
  local actual
  if command -v sha256sum >/dev/null 2>&1; then
    actual=$(sha256sum \"$archive\" | cut -d ' ' -f 1)
  elif command -v shasum >/dev/null 2>&1; then
    actual=$(shasum -a 256 \"$archive\" | cut -d ' ' -f 1)
  else
    die \"executable not found in PATH: sha256sum or shasum\"
  fi
  [ \"$actual\" = \"$SOURCE_SHA256\" ] \\
    || die \"source sha256 mismatch: expected $SOURCE_SHA256 but got $actual\"
}}

prepare_source_archive() {{
  local dry_run=\"$1\"
  local source_archive=\"$2\"
  local source_url=\"$3\"
  local dest=\"$4\"
  require_absolute_path \"$dest\" \"source archive destination\"
  if [ \"$dry_run\" = 0 ]; then
    mkdir -p \"$(dirname \"$dest\")\"
  fi
  if [ -n \"$source_archive\" ]; then
    require_nonempty_file \"$source_archive\"
    run_cmd \"$dry_run\" cp \"$source_archive\" \"$dest\"
  else
    [ -n \"$source_url\" ] || die \"source URL is empty\"
    maybe_require_exe \"$dry_run\" curl
    run_cmd \"$dry_run\" curl -fL --retry 3 --output \"$dest\" \"$source_url\"
  fi
  validate_source_archive \"$dry_run\" \"$dest\"
  verify_source_sha256 \"$dry_run\" \"$dest\"
}}
")

(define (rpm-build-script-content c)
  f"{(rpm-script-header "build-rpm.sh")}SCRIPT_DIR=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)
source \"$SCRIPT_DIR/rpm-common.sh\"

usage() {{
  cat <<'USAGE'
Usage: scripts/build-rpm.sh --artifact-dir PATH --work-dir PATH --rpm-system SYSTEM --rpm-release RELEASE --rpm-arch ARCH [options]

Build a binary RPM and matching SRPM from the selected concrete spec. All
mutable paths are named.

Options:
  --source-archive PATH  Local {(rpm-source-archive-name c)} to copy into rpmbuild.
  --source-url URL       Source archive URL. Defaults to the generated release URL.
  --artifact-dir PATH    Directory that receives the final .rpm.
  --work-dir PATH        Build work directory for rpmbuild.
  --rpm-system SYSTEM    el9, fc40, fc41, fc43, fc44, openeuler2203, or openeuler2403.
  --rpm-release RELEASE  Package release base, for example 1. The system suffix is appended separately.
  --cache-mode MODE      cached or postinstall. Defaults to cached.
  --prefix PATH          Install prefix inside the package. Defaults to generated /usr.
  --rpm-arch ARCH        x86_64, amd64, x64, aarch64, or arm64.
  --jobs N               Parallel jobs passed to rpmbuild through _smp_mflags.
  --rpmbuild-arg ARG     Extra rpmbuild argument. May be repeated.
  --reuse-build          Build on the tree an earlier run left in the same
                         --work-dir (that run passes --rpmbuild-arg --noclean):
                         keeps the rpmbuild tree and skips %prep, so %build
                         finds the compiled sources.
  --dry-run              Print checks and commands without writing outputs.
USAGE
}}

DRY_RUN=0
SOURCE_ARCHIVE=
SOURCE_URL=\"$DEFAULT_SOURCE_URL\"
SOURCE_URL_EXPLICIT=0
ARTIFACT_DIR=
WORK_DIR=
RPM_SYSTEM=
RPM_RELEASE=
RPM_ARCH=
JOBS=1
PREFIX=\"$DEFAULT_PREFIX\"
CACHE_MODE=\"$DEFAULT_CACHE_MODE\"
RPMBUILD_ARGS=()
REUSE_BUILD=0

while [ $# -gt 0 ]; do
  case \"$1\" in
    --source-archive) [ $# -ge 2 ] || usage_error \"missing value for --source-archive\"; SOURCE_ARCHIVE=\"$2\"; shift 2 ;;
    --source-url) [ $# -ge 2 ] || usage_error \"missing value for --source-url\"; SOURCE_URL=\"$2\"; SOURCE_URL_EXPLICIT=1; shift 2 ;;
    --artifact-dir) [ $# -ge 2 ] || usage_error \"missing value for --artifact-dir\"; ARTIFACT_DIR=\"$2\"; shift 2 ;;
    --work-dir) [ $# -ge 2 ] || usage_error \"missing value for --work-dir\"; WORK_DIR=\"$2\"; shift 2 ;;
    --rpm-system) [ $# -ge 2 ] || usage_error \"missing value for --rpm-system\"; RPM_SYSTEM=\"$2\"; shift 2 ;;
    --rpm-release) [ $# -ge 2 ] || usage_error \"missing value for --rpm-release\"; RPM_RELEASE=\"$2\"; shift 2 ;;
    --cache-mode) [ $# -ge 2 ] || usage_error \"missing value for --cache-mode\"; CACHE_MODE=\"$2\"; shift 2 ;;
    --prefix) [ $# -ge 2 ] || usage_error \"missing value for --prefix\"; PREFIX=\"$2\"; shift 2 ;;
    --rpm-arch) [ $# -ge 2 ] || usage_error \"missing value for --rpm-arch\"; RPM_ARCH=\"$2\"; shift 2 ;;
    --jobs) [ $# -ge 2 ] || usage_error \"missing value for --jobs\"; JOBS=\"$2\"; shift 2 ;;
    --rpmbuild-arg) [ $# -ge 2 ] || usage_error \"missing value for --rpmbuild-arg\"; RPMBUILD_ARGS+=(\"$2\"); shift 2 ;;
    --reuse-build) REUSE_BUILD=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --help) usage; exit 0 ;;
    *) usage_error \"unknown option: $1\" ;;
  esac
done

REPO_ROOT=$(repo_root_from_script)
require_repo_root \"$REPO_ROOT\"
[ -n \"$ARTIFACT_DIR\" ] || usage_error \"--artifact-dir is required\"
[ -n \"$WORK_DIR\" ] || usage_error \"--work-dir is required\"
[ -n \"$RPM_SYSTEM\" ] || usage_error \"--rpm-system is required\"
[ -n \"$RPM_RELEASE\" ] || usage_error \"--rpm-release is required\"
[ -n \"$RPM_ARCH\" ] || usage_error \"--rpm-arch is required\"
validate_rpm_system \"$RPM_SYSTEM\"
validate_rpm_release \"$RPM_RELEASE\"
validate_cache_mode \"$CACHE_MODE\"
NORMALIZED_ARCH=$(normalize_arch \"$RPM_ARCH\")
RPM_PACKAGE_NAME=$(package_name_for_cache_mode \"$CACHE_MODE\")
if [ -n \"$SOURCE_ARCHIVE\" ] && [ \"$SOURCE_URL_EXPLICIT\" = 1 ]; then
  usage_error \"use either --source-archive or --source-url, not both\"
fi

maybe_require_exe \"$DRY_RUN\" tar
maybe_require_exe \"$DRY_RUN\" awk
maybe_require_exe \"$DRY_RUN\" rpm
maybe_require_exe \"$DRY_RUN\" rpmbuild

RPMBUILD_ROOT=\"$WORK_DIR/rpmbuild\"
SOURCE_SPEC_NAME=$(spec_name_for_cache_mode \"$CACHE_MODE\")
SPEC_PATH=\"$RPMBUILD_ROOT/SPECS/$BASE_PACKAGE_NAME.spec\"
SOURCE_PATH=\"$RPMBUILD_ROOT/SOURCES/$SOURCE_ARCHIVE_NAME\"
RPM_FULL_RELEASE=$(rpm_full_release \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$CACHE_MODE\")
RPM_NAME=$(rpm_name_for_arch \"$NORMALIZED_ARCH\" \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$CACHE_MODE\")
RPM_OUTPUT=\"$RPMBUILD_ROOT/RPMS/$NORMALIZED_ARCH/$RPM_NAME\"
SRPM_NAME=$(srpm_name \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$CACHE_MODE\")
SRPM_OUTPUT=\"$RPMBUILD_ROOT/SRPMS/$SRPM_NAME\"

printf 'Repository root: %s\\n' \"$REPO_ROOT\"
printf 'RPM system: %s\\n' \"$RPM_SYSTEM\"
printf 'RPM release: %s\\n' \"$RPM_RELEASE\"
printf 'RPM full release: %s\\n' \"$RPM_FULL_RELEASE\"
printf 'RPM cache mode: %s\\n' \"$CACHE_MODE\"
printf 'RPM package name: %s\\n' \"$RPM_PACKAGE_NAME\"
printf 'Source archive: %s\\n' \"${{SOURCE_ARCHIVE:-$SOURCE_URL}}\"
printf 'RPM output: %s\\n' \"$ARTIFACT_DIR/$RPM_NAME\"

# --reuse-build: the earlier build records its settings here and a reuse
# must match them, so a tree built for another prefix, system, arch or
# source is never packaged
REUSE_STAMP=\"$WORK_DIR/reuse-build.settings\"
REUSE_SETTINGS=\"system=$RPM_SYSTEM release=$RPM_RELEASE arch=$NORMALIZED_ARCH prefix=$PREFIX source=$(basename \"$SOURCE_PATH\")\"
if [ \"$REUSE_BUILD\" = 1 ]; then
  if [ \"$DRY_RUN\" = 0 ]; then
    [ -f \"$REUSE_STAMP\" ] || usage_error \"--reuse-build needs an earlier successful build in $WORK_DIR\"
    [ \"$(cat \"$REUSE_STAMP\")\" = \"$REUSE_SETTINGS\" ] || usage_error \"--reuse-build settings differ from the earlier build: $(cat \"$REUSE_STAMP\") vs $REUSE_SETTINGS\"
    find \"$RPMBUILD_ROOT/BUILD\" -mindepth 1 -print -quit | grep -q . \\
      || usage_error \"--reuse-build found no build tree in $RPMBUILD_ROOT/BUILD (the earlier build needs --rpmbuild-arg --noclean)\"
    # %prep, which checks the archive digest, ran in the earlier build
    require_nonempty_file \"$SOURCE_PATH\"
  fi
  RPMBUILD_ARGS+=(--noprep)
else
  [ \"$DRY_RUN\" = 1 ] || rm -f \"$REUSE_STAMP\"
  prepare_rpmbuild_tree \"$DRY_RUN\" \"$RPMBUILD_ROOT\"
fi
if [ \"$DRY_RUN\" = 0 ]; then
  materialize_spec \"$REPO_ROOT/SPECS/$SOURCE_SPEC_NAME\" \"$SPEC_PATH\" \"$CACHE_MODE\" \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$PREFIX\"
fi
if [ \"$REUSE_BUILD\" = 0 ]; then
  prepare_source_archive \"$DRY_RUN\" \"$SOURCE_ARCHIVE\" \"$SOURCE_URL\" \"$SOURCE_PATH\"
fi
if [ \"${{#RPMBUILD_ARGS[@]}}\" -gt 0 ]; then
  run_cmd \"$DRY_RUN\" rpmbuild -ba --target \"$NORMALIZED_ARCH\" \\
    --define \"_topdir $RPMBUILD_ROOT\" \\
    --define \"_build_id_links none\" \\
    --define \"_sysconfdir /etc\" \\
    --define \"package_prefix $PREFIX\" \\
    --define \"_smp_mflags -j$JOBS\" \\
    \"${{RPMBUILD_ARGS[@]}}\" \\
    \"$SPEC_PATH\"
else
  run_cmd \"$DRY_RUN\" rpmbuild -ba --target \"$NORMALIZED_ARCH\" \\
    --define \"_topdir $RPMBUILD_ROOT\" \\
    --define \"_build_id_links none\" \\
    --define \"_sysconfdir /etc\" \\
    --define \"package_prefix $PREFIX\" \\
    --define \"_smp_mflags -j$JOBS\" \\
    \"$SPEC_PATH\"
fi

if [ \"$DRY_RUN\" = 1 ]; then
  printf 'Would copy RPM artifact: %s -> %s\\n' \"$RPM_OUTPUT\" \"$ARTIFACT_DIR/$RPM_NAME\"
else
  require_nonempty_file \"$RPM_OUTPUT\"
  require_nonempty_file \"$SRPM_OUTPUT\"
  if [ \"$REUSE_BUILD\" = 0 ]; then
    printf '%s\\n' \"$REUSE_SETTINGS\" > \"$REUSE_STAMP\"
  fi
  mkdir -p \"$ARTIFACT_DIR\"
  cp \"$RPM_OUTPUT\" \"$ARTIFACT_DIR/$RPM_NAME\"
  \"$REPO_ROOT/scripts/verify-rpm.sh\" --rpm \"$ARTIFACT_DIR/$RPM_NAME\" --rpm-system \"$RPM_SYSTEM\" --rpm-release \"$RPM_RELEASE\" --rpm-arch \"$NORMALIZED_ARCH\" --cache-mode \"$CACHE_MODE\" --prefix \"$PREFIX\"
  printf 'RPM package: %s\\n' \"$ARTIFACT_DIR/$RPM_NAME\"
fi
")

(define (rpm-build-srpm-script-content c)
  f"{(rpm-script-header "build-srpm.sh")}SCRIPT_DIR=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)
source \"$SCRIPT_DIR/rpm-common.sh\"

usage() {{
  cat <<'USAGE'
Usage: scripts/build-srpm.sh --artifact-dir PATH --work-dir PATH --rpm-system SYSTEM --rpm-release RELEASE --rpm-arch ARCH [options]

Build a source RPM from the selected concrete flavor spec.

Options:
  --source-archive PATH  Local {(rpm-source-archive-name c)} to copy into rpmbuild.
  --source-url URL       Source archive URL. Defaults to the generated release URL.
  --artifact-dir PATH    Directory that receives the final .src.rpm.
  --work-dir PATH        Build work directory for rpmbuild.
  --rpm-system SYSTEM    el9, fc40, fc41, fc43, fc44, openeuler2203, or openeuler2403.
  --rpm-release RELEASE  Package release base, for example 1. The system suffix is appended separately.
  --cache-mode MODE      cached or postinstall. Defaults to cached.
  --prefix PATH          Install prefix inside the package. Defaults to generated /usr.
  --rpm-arch ARCH        x86_64, amd64, x64, aarch64, or arm64.
  --jobs N               Parallel jobs recorded in generated build macros.
  --rpmbuild-arg ARG     Extra rpmbuild argument. May be repeated.
  --dry-run              Print checks and commands without writing outputs.
USAGE
}}

DRY_RUN=0
SOURCE_ARCHIVE=
SOURCE_URL=\"$DEFAULT_SOURCE_URL\"
SOURCE_URL_EXPLICIT=0
ARTIFACT_DIR=
WORK_DIR=
RPM_SYSTEM=
RPM_RELEASE=
RPM_ARCH=
JOBS=1
PREFIX=\"$DEFAULT_PREFIX\"
CACHE_MODE=\"$DEFAULT_CACHE_MODE\"
RPMBUILD_ARGS=()

while [ $# -gt 0 ]; do
  case \"$1\" in
    --source-archive) [ $# -ge 2 ] || usage_error \"missing value for --source-archive\"; SOURCE_ARCHIVE=\"$2\"; shift 2 ;;
    --source-url) [ $# -ge 2 ] || usage_error \"missing value for --source-url\"; SOURCE_URL=\"$2\"; SOURCE_URL_EXPLICIT=1; shift 2 ;;
    --artifact-dir) [ $# -ge 2 ] || usage_error \"missing value for --artifact-dir\"; ARTIFACT_DIR=\"$2\"; shift 2 ;;
    --work-dir) [ $# -ge 2 ] || usage_error \"missing value for --work-dir\"; WORK_DIR=\"$2\"; shift 2 ;;
    --rpm-system) [ $# -ge 2 ] || usage_error \"missing value for --rpm-system\"; RPM_SYSTEM=\"$2\"; shift 2 ;;
    --rpm-release) [ $# -ge 2 ] || usage_error \"missing value for --rpm-release\"; RPM_RELEASE=\"$2\"; shift 2 ;;
    --cache-mode) [ $# -ge 2 ] || usage_error \"missing value for --cache-mode\"; CACHE_MODE=\"$2\"; shift 2 ;;
    --prefix) [ $# -ge 2 ] || usage_error \"missing value for --prefix\"; PREFIX=\"$2\"; shift 2 ;;
    --rpm-arch) [ $# -ge 2 ] || usage_error \"missing value for --rpm-arch\"; RPM_ARCH=\"$2\"; shift 2 ;;
    --jobs) [ $# -ge 2 ] || usage_error \"missing value for --jobs\"; JOBS=\"$2\"; shift 2 ;;
    --rpmbuild-arg) [ $# -ge 2 ] || usage_error \"missing value for --rpmbuild-arg\"; RPMBUILD_ARGS+=(\"$2\"); shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --help) usage; exit 0 ;;
    *) usage_error \"unknown option: $1\" ;;
  esac
done

REPO_ROOT=$(repo_root_from_script)
require_repo_root \"$REPO_ROOT\"
[ -n \"$ARTIFACT_DIR\" ] || usage_error \"--artifact-dir is required\"
[ -n \"$WORK_DIR\" ] || usage_error \"--work-dir is required\"
[ -n \"$RPM_SYSTEM\" ] || usage_error \"--rpm-system is required\"
[ -n \"$RPM_RELEASE\" ] || usage_error \"--rpm-release is required\"
[ -n \"$RPM_ARCH\" ] || usage_error \"--rpm-arch is required\"
validate_rpm_system \"$RPM_SYSTEM\"
validate_rpm_release \"$RPM_RELEASE\"
validate_cache_mode \"$CACHE_MODE\"
NORMALIZED_ARCH=$(normalize_arch \"$RPM_ARCH\")
if [ -n \"$SOURCE_ARCHIVE\" ] && [ \"$SOURCE_URL_EXPLICIT\" = 1 ]; then
  usage_error \"use either --source-archive or --source-url, not both\"
fi

maybe_require_exe \"$DRY_RUN\" tar
maybe_require_exe \"$DRY_RUN\" awk
maybe_require_exe \"$DRY_RUN\" rpmbuild

RPMBUILD_ROOT=\"$WORK_DIR/rpmbuild-srpm\"
SOURCE_SPEC_NAME=$(spec_name_for_cache_mode \"$CACHE_MODE\")
SPEC_PATH=\"$RPMBUILD_ROOT/SPECS/$BASE_PACKAGE_NAME.spec\"
SOURCE_PATH=\"$RPMBUILD_ROOT/SOURCES/$SOURCE_ARCHIVE_NAME\"
RPM_FULL_RELEASE=$(rpm_full_release \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$CACHE_MODE\")
SRPM_NAME=$(srpm_name \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$CACHE_MODE\")
SRPM_OUTPUT=\"$RPMBUILD_ROOT/SRPMS/$SRPM_NAME\"

printf 'Repository root: %s\\n' \"$REPO_ROOT\"
printf 'RPM system: %s\\n' \"$RPM_SYSTEM\"
printf 'RPM release: %s\\n' \"$RPM_RELEASE\"
printf 'RPM full release: %s\\n' \"$RPM_FULL_RELEASE\"
printf 'RPM cache mode: %s\\n' \"$CACHE_MODE\"
printf 'Source archive: %s\\n' \"${{SOURCE_ARCHIVE:-$SOURCE_URL}}\"
printf 'SRPM output: %s\\n' \"$ARTIFACT_DIR/$SRPM_NAME\"

prepare_rpmbuild_tree \"$DRY_RUN\" \"$RPMBUILD_ROOT\"
if [ \"$DRY_RUN\" = 0 ]; then
  materialize_spec \"$REPO_ROOT/SPECS/$SOURCE_SPEC_NAME\" \"$SPEC_PATH\" \"$CACHE_MODE\" \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$PREFIX\"
fi
prepare_source_archive \"$DRY_RUN\" \"$SOURCE_ARCHIVE\" \"$SOURCE_URL\" \"$SOURCE_PATH\"
if [ \"${{#RPMBUILD_ARGS[@]}}\" -gt 0 ]; then
  run_cmd \"$DRY_RUN\" rpmbuild -bs --target \"$NORMALIZED_ARCH\" \\
    --define \"_topdir $RPMBUILD_ROOT\" \\
    --define \"_sysconfdir /etc\" \\
    --define \"package_prefix $PREFIX\" \\
    --define \"_smp_mflags -j$JOBS\" \\
    \"${{RPMBUILD_ARGS[@]}}\" \\
    \"$SPEC_PATH\"
else
  run_cmd \"$DRY_RUN\" rpmbuild -bs --target \"$NORMALIZED_ARCH\" \\
    --define \"_topdir $RPMBUILD_ROOT\" \\
    --define \"_sysconfdir /etc\" \\
    --define \"package_prefix $PREFIX\" \\
    --define \"_smp_mflags -j$JOBS\" \\
    \"$SPEC_PATH\"
fi

if [ \"$DRY_RUN\" = 1 ]; then
  printf 'Would copy SRPM artifact: %s -> %s\\n' \"$SRPM_OUTPUT\" \"$ARTIFACT_DIR/$SRPM_NAME\"
else
  require_nonempty_file \"$SRPM_OUTPUT\"
  mkdir -p \"$ARTIFACT_DIR\"
  cp \"$SRPM_OUTPUT\" \"$ARTIFACT_DIR/$SRPM_NAME\"
  printf 'SRPM package: %s\\n' \"$ARTIFACT_DIR/$SRPM_NAME\"
fi
")

(define (rpm-verify-script-content c)
  f"{(rpm-script-header "verify-rpm.sh")}SCRIPT_DIR=$(CDPATH= cd -- \"$(dirname -- \"$0\")\" && pwd)
source \"$SCRIPT_DIR/rpm-common.sh\"

usage() {{
  cat <<'USAGE'
Usage: scripts/verify-rpm.sh --rpm PATH --rpm-system SYSTEM --rpm-release RELEASE --rpm-arch ARCH [--cache-mode MODE] [--prefix PATH] [--dry-run]

Validate RPM metadata and payload ownership boundaries.
USAGE
}}

DRY_RUN=0
RPM_PATH=
RPM_SYSTEM=
RPM_RELEASE=
RPM_ARCH=
CACHE_MODE=\"$DEFAULT_CACHE_MODE\"
PREFIX=\"$DEFAULT_PREFIX\"

while [ $# -gt 0 ]; do
  case \"$1\" in
    --rpm) [ $# -ge 2 ] || usage_error \"missing value for --rpm\"; RPM_PATH=\"$2\"; shift 2 ;;
    --rpm-system) [ $# -ge 2 ] || usage_error \"missing value for --rpm-system\"; RPM_SYSTEM=\"$2\"; shift 2 ;;
    --rpm-release) [ $# -ge 2 ] || usage_error \"missing value for --rpm-release\"; RPM_RELEASE=\"$2\"; shift 2 ;;
    --rpm-arch) [ $# -ge 2 ] || usage_error \"missing value for --rpm-arch\"; RPM_ARCH=\"$2\"; shift 2 ;;
    --cache-mode) [ $# -ge 2 ] || usage_error \"missing value for --cache-mode\"; CACHE_MODE=\"$2\"; shift 2 ;;
    --prefix) [ $# -ge 2 ] || usage_error \"missing value for --prefix\"; PREFIX=\"$2\"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --help) usage; exit 0 ;;
    *) usage_error \"unknown option: $1\" ;;
  esac
done

REPO_ROOT=$(repo_root_from_script)
require_repo_root \"$REPO_ROOT\"
[ -n \"$RPM_PATH\" ] || usage_error \"--rpm is required\"
[ -n \"$RPM_SYSTEM\" ] || usage_error \"--rpm-system is required\"
[ -n \"$RPM_RELEASE\" ] || usage_error \"--rpm-release is required\"
[ -n \"$RPM_ARCH\" ] || usage_error \"--rpm-arch is required\"
validate_rpm_system \"$RPM_SYSTEM\"
validate_rpm_release \"$RPM_RELEASE\"
validate_cache_mode \"$CACHE_MODE\"
require_absolute_path \"$PREFIX\" \"prefix\"
NORMALIZED_ARCH=$(normalize_arch \"$RPM_ARCH\")
RPM_PACKAGE_NAME=$(package_name_for_cache_mode \"$CACHE_MODE\")
RPM_FULL_RELEASE=$(rpm_full_release \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$CACHE_MODE\")
EXPECTED_RPM=$(rpm_name_for_arch \"$NORMALIZED_ARCH\" \"$RPM_RELEASE\" \"$RPM_SYSTEM\" \"$CACHE_MODE\")

if [ \"$DRY_RUN\" = 1 ]; then
  printf 'Would verify RPM: %s\\n' \"$RPM_PATH\"
  printf 'Would expect RPM system: %s\\n' \"$RPM_SYSTEM\"
  printf 'Would expect RPM release: %s\\n' \"$RPM_RELEASE\"
  printf 'Would expect RPM full release: %s\\n' \"$RPM_FULL_RELEASE\"
  printf 'Would expect RPM cache mode: %s\\n' \"$CACHE_MODE\"
  printf 'Would expect RPM prefix: %s\\n' \"$PREFIX\"
  printf 'Would expect RPM package name: %s\\n' \"$RPM_PACKAGE_NAME\"
  printf 'Would expect RPM basename: %s\\n' \"$EXPECTED_RPM\"
  exit 0
fi

require_exe rpm
require_nonempty_file \"$RPM_PATH\"
[ \"$(basename \"$RPM_PATH\")\" = \"$EXPECTED_RPM\" ] || die \"RPM basename does not match expected $EXPECTED_RPM: $RPM_PATH\"

metadata=$(rpm -qip \"$RPM_PATH\")
printf '%s\\n' \"$metadata\"
printf '%s\\n' \"$metadata\" | grep -F \"Name        : $RPM_PACKAGE_NAME\" >/dev/null || die \"RPM metadata missing expected name\"
printf '%s\\n' \"$metadata\" | grep -F \"Version     : $PACKAGE_VERSION\" >/dev/null || die \"RPM metadata missing expected version\"
printf '%s\\n' \"$metadata\" | grep -F \"Release     : $RPM_FULL_RELEASE\" >/dev/null || die \"RPM metadata missing expected release\"
printf '%s\\n' \"$metadata\" | grep -F \"Architecture: $NORMALIZED_ARCH\" >/dev/null || die \"RPM metadata missing expected architecture\"

payload=$(rpm -qpl \"$RPM_PATH\")
if printf '%s\\n' \"$payload\" | grep -E '/racket-compiled-cache[.]log$' >/dev/null; then
  die \"RPM payload unexpectedly includes racket compiled cache debug log\"
fi
if printf '%s\\n' \"$payload\" | grep -Eq '^/usr$|^/usr/(bin|lib|lib64|share)$'; then
  die \"RPM payload claims shared /usr parent directory\"
fi
immutable_cache_root=\"$PREFIX/lib/racket/$PACKAGE_VERSION/compiled-cache\"
if [ \"$CACHE_MODE\" = postinstall ]; then
  if printf '%s\\n' \"$payload\" | grep -F \"$immutable_cache_root/\" | grep -E '[.]zo$' >/dev/null; then
    die \"postinstall RPM payload unexpectedly includes immutable compiled cache .zo files\"
  fi
else
  printf '%s\\n' \"$payload\" | grep -F \"$immutable_cache_root/\" | grep -E '[.]zo$' >/dev/null \\
    || die \"cached RPM payload does not include immutable compiled cache .zo files\"
  runtime_collects_cache=\"$immutable_cache_root/${{PREFIX#/}}/share/racket/collects\"
  printf '%s\\n' \"$payload\" | grep -F \"$runtime_collects_cache/\" | grep -E '[.]zo$' >/dev/null \\
    || die \"cached RPM payload does not include runtime-keyed collects cache .zo files\"
  runtime_pkgs_cache=\"$immutable_cache_root/${{PREFIX#/}}/share/racket/pkgs\"
  printf '%s\\n' \"$payload\" | grep -F \"$runtime_pkgs_cache/\" | grep -E '[.]zo$' >/dev/null \\
    || die \"cached RPM payload does not include runtime-keyed package cache .zo files\"
fi
provides=$(rpm -qp --provides \"$RPM_PATH\")
printf '%s\\n' \"$provides\" | grep -F \"$BASE_PACKAGE_NAME(cache-mode-$CACHE_MODE)\" >/dev/null \\
  || die \"RPM metadata is missing cache-mode capability\"
scripts=$(rpm -qp --scripts \"$RPM_PATH\")
if [ \"$CACHE_MODE\" = postinstall ]; then
  printf '%s\\n' \"$scripts\" | grep -F \"$PREFIX/bin/racket -U\" | grep -F -- '-R \"$compiled_cache_root\"' | grep -F -- \"-X $PREFIX/share/racket/collects\" | grep -F -- '-G \"$setup_config_dir\" -N raco -l- raco setup' | grep -F -- '--no-user' >/dev/null \\
    || die \"RPM scriptlets do not build the system compiled cache\"
  printf '%s\\n' \"$scripts\" | grep -F 'could not prepare isolated Racket setup config' >/dev/null \\
    || die \"RPM scriptlets do not isolate setup from installed cache-root policy\"
  printf '%s\\n' \"$scripts\" | grep -F 'rm -rf \"$compiled_cache_root\"' >/dev/null \\
    || die \"RPM scriptlets do not reset the compiled cache before Racket starts\"
else
  if printf '%s\\n' \"$scripts\" | grep -F 'raco setup' >/dev/null; then
    die \"cached RPM scriptlets unexpectedly build the system compiled cache\"
  fi
fi
if printf '%s\\n' \"$scripts\" | grep -E -- '--system|--reset-cache|--unsafe-delete-all' >/dev/null; then
  die \"RPM scriptlets retain in-process compiled-cache reset options\"
fi
printf '%s\\n' \"$scripts\" | grep -F \"rm -rf \\\"/var/cache/racket/$PACKAGE_VERSION/compiled\\\"\" >/dev/null \\
  || die \"RPM scriptlets do not purge the versioned dynamic cache directory\"
printf '%s\\n' \"$scripts\" | grep -F \"rm -f \\\"/var/cache/racket/$PACKAGE_VERSION/racket-compiled-cache.log\\\"\" >/dev/null \\
  || die \"RPM scriptlets do not purge the compiled cache debug log\"
printf '%s\\n' \"$scripts\" | grep -F 'rm -rf /var/cache/racket/compiled' >/dev/null \\
  || die \"RPM scriptlets do not purge the legacy unversioned cache\"
if printf '%s\\n' \"$scripts\" | grep -E 'rpm -q|racket9-cached|other_package=' >/dev/null; then
  die \"RPM scriptlets retain obsolete cross-package lifecycle checks\"
fi
printf 'Validated RPM: %s\\n' \"$RPM_PATH\"
")

(define (assert-rpm-repo-root! c #:write? [write? #t])
  (begin
    (define root (cfg-rpm-repo-root c))
    (assert-directory 'rpm-repo root)
    (assert-directory 'rpm-repo (build-path root ".git"))
    (when write?
      (assert-writable-directory 'rpm-repo root)
    ) ; end when write check requested
  ) ; end begin assert-rpm-repo-root!
) ; end define assert-rpm-repo-root!

(define (delete-generated-file-if-present! who path markers)
  (begin
    (define p (complete-path* path))
    (when (file-exists? p)
      (define content (file->string p))
      (unless (for/or ([marker (in-list markers)])
                (string-contains? content marker))
        (raise-user-error who "~a"
                          f"refusing to delete file without generated marker: {(clean-path-string p)}")
      ) ; end unless generated marker present
      (delete-file p)
      (println/flush f"Removed stale generated file: {(clean-path-string p)}")
    ) ; end when generated file exists
  ) ; end begin delete-generated-file-if-present!
) ; end define delete-generated-file-if-present!

(define (remove-rpm-spec-stale-outputs! c)
  (begin
    (delete-generated-file-if-present!
     'write-rpm-spec-scaffold!
     (rpm-legacy-definition-spec-path c)
     '("%{!?cache_mode:%global cache_mode"
       "%global cached_package_name"))
    (delete-generated-file-if-present!
     'write-rpm-spec-scaffold!
     (build-path (cfg-rpm-repo-root c) f"{(cfg-package-name c)}.repo")
     (list generated-rpm-repository-notice-marker))
    (void)
  ) ; end begin remove-rpm-spec-stale-outputs!
) ; end define remove-rpm-spec-stale-outputs!

(define (rpm-spec-output-paths c)
  (append
   (list (rpm-repo-gitignore-path c))
   (for/list ([cache-mode (in-list rpm-cache-modes)])
     (rpm-definition-spec-path c cache-mode))
   (for/list ([system (in-list rpm-supported-systems)])
     (rpm-repository-file-path c system))
   (list
         (rpm-definition-source-keep-path c)
         (rpm-script-path c "rpm-common.sh")
         (rpm-script-path c "build-rpm.sh")
         (rpm-script-path c "build-srpm.sh")
         (rpm-script-path c "verify-rpm.sh")
         (rpm-repo-readme-path c))
  ) ; end append rpm spec outputs
) ; end define rpm-spec-output-paths

(define (validate-generated-rpm-script! c name required-needles)
  (begin
    (define path (rpm-script-path c name))
    (assert-nonempty-file 'validate-rpm-spec-scaffold! path)
    (define content (file->string path))
    (define bits (file-or-directory-permissions path 'bits))
    (unless (not (zero? (bitwise-and bits #o111)))
      (raise-user-error 'validate-rpm-spec-scaffold! "~a"
                        f"generated script is not executable: {(clean-path-string path)}")
    ) ; end unless executable bit present
    (for ([needle (in-list (cons "set -euo pipefail" required-needles))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-rpm-spec-scaffold! "~a"
                          f"generated script {name} is missing: {needle}")
      ) ; end unless script content contains needle
    ) ; end for script needle
  ) ; end begin validate-generated-rpm-script!
) ; end define validate-generated-rpm-script!

(define (validate-rpm-spec-scaffold! c)
  (begin
    (assert-nonempty-file 'validate-rpm-spec-scaffold! (rpm-repo-readme-path c))
    (assert-nonempty-file 'validate-rpm-spec-scaffold! (rpm-repo-gitignore-path c))
    (assert-file 'validate-rpm-spec-scaffold! (rpm-definition-source-keep-path c))
    (for ([system (in-list rpm-supported-systems)])
      (validate-rpm-repository-file! c system)
    ) ; end for rpm repository client files
    (for ([cache-mode (in-list rpm-cache-modes)])
      (validate-rpm-spec! c
                          (rpm-definition-spec-path c cache-mode)
                          (formula-source-url c)
                          cache-mode)
    ) ; end for generated rpm specs
    (define readme-content (file->string (rpm-repo-readme-path c)))
    (for ([needle (in-list (list "generated RPM packaging and two-channel repository"
                                 "SPECS/"
                                 "SOURCES/"
                                 "scripts/build-rpm.sh"
                                 "repo/cached/SYSTEM/$basearch"
                                 "repo/postinstall/SYSTEM/$basearch"
                                 "--target rpm-repo"
                                 "dnf --refresh distro-sync"
                                 "rpm -q --provides"))])
      (unless (string-contains? readme-content needle)
        (raise-user-error 'validate-rpm-spec-scaffold! "~a"
                          f"generated README is missing: {needle}")
      ) ; end unless readme content contains needle
    ) ; end for readme needle
    (validate-generated-rpm-script! c
                                    "rpm-common.sh"
                                    '("prepare_source_archive"
                                      "validate_source_archive"
                                      "require_repo_root"
                                      "validate_cache_mode"
                                      "package_name_for_cache_mode"
                                      "DEFAULT_CACHE_MODE=cached"
                                      "cache_mode_rank"
                                      "spec_name_for_cache_mode"
                                      "materialize_spec"
                                      "racket9-cached.spec"
                                      "racket9-postinstall.spec"))
    (validate-generated-rpm-script! c
                                    "build-rpm.sh"
                                    '("Usage: scripts/build-rpm.sh"
                                      "rpmbuild -ba"
                                      "--define \"_sysconfdir /etc\""
                                      "--cache-mode"
                                      "materialize_spec"
                                      "SRPM_OUTPUT"
                                      "--dry-run"))
    (validate-generated-rpm-script! c
                                    "build-srpm.sh"
                                    '("Usage: scripts/build-srpm.sh"
                                      "rpmbuild -bs"
                                      "--define \"_sysconfdir /etc\""
                                      "--cache-mode"
                                      "materialize_spec"
                                      "--dry-run"))
    (validate-generated-rpm-script! c
                                    "verify-rpm.sh"
                                    '("rpm -qip"
                                      "rpm -qpl"
                                      "rpm -qp --provides"
                                      "rpm -qp --scripts"
                                      "--cache-mode"
                                      "cached RPM payload does not include immutable compiled cache"
                                      "cached RPM payload does not include runtime-keyed collects cache"
                                      "cached RPM payload does not include runtime-keyed package cache"
                                      "cache-mode-$CACHE_MODE"
                                      "obsolete cross-package lifecycle checks"
                                      "racket compiled cache debug log"
                                      "--dry-run"))
  ) ; end begin validate-rpm-spec-scaffold!
) ; end define validate-rpm-spec-scaffold!

(define (write-rpm-spec-scaffold! c)
  (begin
    (assert-rpm-repo-root! c #:write? #t)
    (remove-rpm-spec-stale-outputs! c)
    (make-directory* (rpm-spec-dir c))
    (make-directory* (rpm-sources-dir c))
    (make-directory* (rpm-scripts-dir c))
    (define source-url (formula-source-url c))
    (define source-sha256 (resolve-rpm-source-sha256! c source-url))
    (write-text-file! (rpm-repo-gitignore-path c) rpm-spec-gitignore-content)
    (for ([system (in-list rpm-supported-systems)])
      (write-text-file! (rpm-repository-file-path c system)
                        (rpm-repository-content c system))
    ) ; end for rpm repository client files
    (for ([cache-mode (in-list rpm-cache-modes)])
      (write-rpm-spec! c
                       (rpm-definition-spec-path c cache-mode)
                       source-url
                       source-sha256
                       cache-mode)
    ) ; end for rpm cache modes
    (write-text-file! (rpm-definition-source-keep-path c) "")
    (write-executable-text-file! (rpm-script-path c "rpm-common.sh")
                                 (rpm-common-script-content c source-sha256))
    (write-executable-text-file! (rpm-script-path c "build-rpm.sh")
                                 (rpm-build-script-content c))
    (write-executable-text-file! (rpm-script-path c "build-srpm.sh")
                                 (rpm-build-srpm-script-content c))
    (write-executable-text-file! (rpm-script-path c "verify-rpm.sh")
                                 (rpm-verify-script-content c))
    (write-text-file! (rpm-repo-readme-path c) (rpm-spec-readme-content c))
    (validate-rpm-spec-scaffold! c)
    (println/flush f"Generated RPM SPEC scaffold: {(clean-path-string (cfg-rpm-repo-root c))}")
  ) ; end begin write-rpm-spec-scaffold!
) ; end define write-rpm-spec-scaffold!

(define (print-rpm-spec-scaffold-dry-run! c)
  (begin
    (assert-rpm-repo-root! c #:write? #f)
    (println/flush f"Would generate RPM SPEC scaffold in: {(clean-path-string (cfg-rpm-repo-root c))}")
    (for ([path (in-list (rpm-spec-output-paths c))])
      (println/flush f"Would generate RPM SPEC file: {(clean-path-string path)}")
    ) ; end for rpm spec output path
  ) ; end begin print-rpm-spec-scaffold-dry-run!
) ; end define print-rpm-spec-scaffold-dry-run!

(define (build-rpm-spec! c)
  (begin
    (println/flush f"RPM SPEC config: {(clean-path-string (cfg-rpm-repo-config c))}")
    (println/flush f"RPM SPEC root: {(clean-path-string (cfg-rpm-repo-root c))}")
    (println/flush f"RPM SPEC package: {(cfg-package-name c)}")
    (if (cfg-dry-run? c)
        (print-rpm-spec-scaffold-dry-run! c)
        (write-rpm-spec-scaffold! c))
  ) ; end begin build-rpm-spec!
) ; end define build-rpm-spec!

(define (rpm-workflows-dir c)
  (build-path (cfg-rpm-repo-root c) ".github" "workflows"))

(define (rpm-ci-workflow-path c)
  (build-path (rpm-workflows-dir c) "build-rpm.yml"))

(define (generated-rpm-code-notice comment-prefix)
  f"{comment-prefix} {generated-rpm-repo-notice-marker}
{comment-prefix} Source of truth: {(generated-source-root)}
{comment-prefix} Humans and LLM agents must change package-racket and regenerate; manual rpm-racket edits are not production-safe.

")

(define (yaml-single-quote value)
  (string-append "'" (regexp-replace* #rx"'" value "''") "'"))

(define (ci-targets-with-cache-modes c targets)
  (for*/list ([target (in-list targets)]
              [cache-mode (in-list package-cache-modes)])
    (define base-id (hash-ref target 'id))
    (hash-set
     (hash-set
      (hash-set target 'id f"{base-id}-{cache-mode}")
      'cache-mode cache-mode)
     'package-name (cfg-package-name c))
  ) ; end for/list expanded cache targets
) ; end define ci-targets-with-cache-modes

(define (rpm-ci-targets-with-cache-modes c targets)
  (for*/list ([target (in-list targets)]
              [cache-mode (in-list rpm-cache-modes)])
    (define base-id (hash-ref target 'id))
    (hash-set
     (hash-set
      (hash-set
       (hash-set target 'id f"{base-id}-{cache-mode}")
       'cache-mode cache-mode)
      'channel cache-mode)
     'package-name (cfg-package-name c))
  ) ; end for/list expanded rpm cache targets
) ; end define rpm-ci-targets-with-cache-modes

(define (assert-single-line-string who key value)
  (begin
    (when (or (string-contains? value "\n")
              (string-contains? value "\r"))
      (raise-user-error who "~a" f"config key must be a single line: {key}")
    ) ; end when newline in config value
    value
  ) ; end begin assert-single-line-string
) ; end define assert-single-line-string

(define (assert-rpm-ci-id value)
  (begin
    (assert-single-line-string 'rpm-ci-config 'id value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.+-]+$" value)
      (raise-user-error 'rpm-ci-config "~a"
                        f"target id must contain only letters, digits, _, ., +, or -: {value}")
    ) ; end unless safe target id
    value
  ) ; end begin assert-rpm-ci-id
) ; end define assert-rpm-ci-id

(define (assert-rpm-ci-runner value)
  (begin
    (assert-single-line-string 'rpm-ci-config 'runner value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.:-]+$" value)
      (raise-user-error 'rpm-ci-config "~a"
                        f"runner must contain only letters, digits, _, ., :, or -: {value}")
    ) ; end unless safe runner
    value
  ) ; end begin assert-rpm-ci-runner
) ; end define assert-rpm-ci-runner

(define (assert-rpm-ci-container value)
  (begin
    (assert-single-line-string 'rpm-ci-config 'container value)
    (unless (regexp-match? #px"^[A-Za-z0-9._/:@-]+$" value)
      (raise-user-error 'rpm-ci-config "~a"
                        f"container must contain only image-reference characters: {value}")
    ) ; end unless safe container
    value
  ) ; end begin assert-rpm-ci-container
) ; end define assert-rpm-ci-container

(define (assert-rpm-ci-package value)
  (begin
    (assert-single-line-string 'rpm-ci-config 'setup-packages value)
    (unless (regexp-match? #px"^[A-Za-z0-9._+:@/-]+$" value)
      (raise-user-error 'rpm-ci-config "~a"
                        f"setup package contains unsupported characters: {value}")
    ) ; end unless safe package
    value
  ) ; end begin assert-rpm-ci-package
) ; end define assert-rpm-ci-package

(define (assert-rpm-ci-artifact-prefix value)
  (begin
    (assert-single-line-string 'rpm-ci-config 'artifact-prefix value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.+-]+$" value)
      (raise-user-error 'rpm-ci-config "~a"
                        f"artifact-prefix must contain only letters, digits, _, ., +, or -: {value}")
    ) ; end unless safe artifact prefix
    value
  ) ; end begin assert-rpm-ci-artifact-prefix
) ; end define assert-rpm-ci-artifact-prefix

(define (assert-rpm-ci-release-tag value)
  (begin
    (assert-single-line-string 'rpm-ci-config 'release-tag value)
    (unless (regexp-match? #px"^[A-Za-z0-9._/-]+$" value)
      (raise-user-error 'rpm-ci-config "~a"
                        f"release-tag must contain only letters, digits, _, ., /, or -: {value}")
    ) ; end unless safe release tag
    value
  ) ; end begin assert-rpm-ci-release-tag
) ; end define assert-rpm-ci-release-tag

(define (assert-rpm-ci-release-name value)
  (assert-single-line-string 'rpm-ci-config 'release-name value))

(define (rpm-ci-normalize-target target)
  (begin
    (unless (hash? target)
      (raise-user-error 'rpm-ci-config "each target must be a hash")
    ) ; end unless target hash
    (define id
      (assert-rpm-ci-id (config-required-string 'rpm-ci-config target 'id)))
    (define system
      (assert-rpm-system (config-required-string 'rpm-ci-config target 'rpm-system)))
    (define release
      (assert-rpm-release (config-required-string 'rpm-ci-config target 'rpm-release)))
    (define arch
      (normalize-rpm-arch (config-required-string 'rpm-ci-config target 'rpm-arch)))
    (define runner
      (assert-rpm-ci-runner (config-required-string 'rpm-ci-config target 'runner)))
    (define container
      (assert-rpm-ci-container (config-required-string 'rpm-ci-config target 'container)))
    (define packages
      (config-required-list 'rpm-ci-config target 'setup-packages))
    (when (null? packages)
      (raise-user-error 'rpm-ci-config "~a" f"target {id} setup-packages must not be empty")
    ) ; end when empty setup packages
    (for ([pkg (in-list packages)])
      (unless (string? pkg)
        (raise-user-error 'rpm-ci-config "~a" f"target {id} setup-packages must contain only strings")
      ) ; end unless package string
      (assert-rpm-ci-package pkg)
    ) ; end for setup package
    (define jobs
      (required-config-positive-integer target 'jobs))
    (hash 'id id
          'rpm-system system
          'rpm-release release
          'rpm-arch arch
          'runner runner
          'container container
          'setup-packages packages
          'jobs jobs)
  ) ; end begin rpm-ci-normalize-target
) ; end define rpm-ci-normalize-target

(define (rpm-ci-target-artifact-name artifact-prefix target)
  f"{artifact-prefix}-{(hash-ref target 'id)}")

(define (rpm-ci-normalized-targets config)
  (begin
    (define raw-targets (config-required-list 'rpm-ci-config config 'targets))
    (when (null? raw-targets)
      (raise-user-error 'rpm-ci-config "targets must not be empty")
    ) ; end when no targets
    (define targets
      (map rpm-ci-normalize-target raw-targets)
    ) ; end define normalized targets
    (define ids (map (lambda (target) (hash-ref target 'id)) targets))
    (unless (= (length ids) (length (remove-duplicates ids string=?)))
      (raise-user-error 'rpm-ci-config "target ids must be unique")
    ) ; end unless unique target ids
    targets
  ) ; end begin rpm-ci-normalized-targets
) ; end define rpm-ci-normalized-targets

(define (validate-rpm-ci-config! config)
  (begin
    (assert-rpm-ci-release-tag (config-required-string 'rpm-ci-config config 'release-tag))
    (assert-rpm-ci-release-name (config-required-string 'rpm-ci-config config 'release-name))
    (assert-rpm-ci-artifact-prefix (config-required-string 'rpm-ci-config config 'artifact-prefix))
    (config-required-boolean 'rpm-ci-config config 'create-release)
    (rpm-ci-normalized-targets config)
    (void)
  ) ; end begin validate-rpm-ci-config!
) ; end define validate-rpm-ci-config!

(define (read-rpm-ci-config c)
  (begin
    (define path (cfg-rpm-ci-config c))
    (define config (read-rktd-hash 'rpm-ci-config path))
    (validate-rpm-ci-config! config)
    config
  ) ; end begin read-rpm-ci-config
) ; end define read-rpm-ci-config

;; ---------------------------------------------------------------------------
;; Dependency images (rpm-ci-config `dependency-image`, optional)
;;
;; openEuler mirrors take 2-26 min per job to install the build
;; dependencies (Fedora and el9 under 2 min), so for the systems listed in
;; `dependency-image-systems` the workflow builds the base container with
;; the packages preinstalled and pushes it to `dependency-image` once; the
;; build and transaction jobs then run in it.  The tag is a hash of the
;; base image, the package set and `dependency-image-epoch`: a new package
;; set gets a new image, and changing the epoch rebuilds all of them to
;; pick up distribution updates.

(define rpm-ci-transaction-packages '("createrepo_c" "findutils" "rpm-build"))

;; written by the image recipe; its presence tells the smoke and transaction
;; steps that the runtime Requires are preinstalled
(define rpm-ci-image-marker "/etc/rpm-racket-deps-image")

;; the Dockerfile step that installs $PACKAGES; part of the image tag hash,
;; so changing it builds new images without an epoch bump
(define rpm-ci-image-run
  (string-append
   "RUN set -eu; if command -v dnf >/dev/null 2>&1; then pm=dnf; else pm=yum; fi; for attempt in 1 2 3; do if $pm -y install $PACKAGES; then break; fi; if [ \"$attempt\" = 3 ]; then exit 1; fi; $pm clean all; sleep $((attempt * 15)); done; $pm clean all; echo $PACKAGES > " rpm-ci-image-marker))

(define (rpm-ci-dependency-image-config config)
  (begin
    (define image (hash-ref config 'dependency-image #f))
    (cond
      [(not image) #f]
      [else
       (unless (and (string? image)
                    (regexp-match? #px"^ghcr\\.io/[a-z0-9._-]+/[a-z0-9._/-]+$" image))
         (raise-user-error 'rpm-ci-config "~a"
                           f"dependency-image must be a lowercase ghcr.io image name without a tag: {image}")
       ) ; end unless image name
       (define systems (config-required-list 'rpm-ci-config config 'dependency-image-systems))
       (unless (and (pair? systems) (andmap string? systems))
         (raise-user-error 'rpm-ci-config "dependency-image-systems must be a non-empty list of strings")
       ) ; end unless systems
       (when (member "el9" systems)
         ;; el9 needs CRB enabled before the install, which the image recipe does not do
         (raise-user-error 'rpm-ci-config "dependency-image-systems must not include el9")
       ) ; end when el9
       (define epoch (config-required-string 'rpm-ci-config config 'dependency-image-epoch))
       (unless (regexp-match? #px"^[A-Za-z0-9._-]+$" epoch)
         (raise-user-error 'rpm-ci-config "~a" f"dependency-image-epoch has invalid characters: {epoch}")
       ) ; end unless epoch
       (hash 'image image 'systems systems 'epoch epoch)]
    ) ; end cond image configured
  ) ; end begin rpm-ci-dependency-image-config
) ; end define rpm-ci-dependency-image-config

;; packages baked into a target's image: the build set, what the
;; transaction job installs and the RPM's runtime Requires, sorted and
;; without duplicates
(define (rpm-ci-image-packages target)
  (sort (remove-duplicates (append (hash-ref target 'setup-packages)
                                   rpm-ci-transaction-packages
                                   rpm-runtime-requires))
        string<?))

;; shell function for the smoke and transaction steps (after pm is set).
;; In a dependency image (marker written by rpm-ci-image-run) the runtime
;; Requires are preinstalled, so the built RPM installs with every
;; repository disabled: with them enabled dnf first downloads the
;; distribution metadata, which took 24-41 min from the openEuler mirror
;; (rc run 49242466767).  The marker lists the image's packages; if one is
;; missing, or the offline install fails to resolve, the install falls back
;; to the repositories with a warning annotation (the package set in the
;; image is then stale, the job slow but still correct).  An offline
;; attempt that failed after changing the installed set is an error, not
;; a fallback: the retry would find the package installed and exit 0.
;; Rows without an image always use the repositories.
(define rpm-ci-install-local-function
  (string-append
   "          install_local_rpms() {
            local before
            # shellcheck disable=SC2046
            if [ -e " rpm-ci-image-marker " ] && rpm -q --whatprovides $(cat " rpm-ci-image-marker ") >/dev/null; then
              before=$(rpm -qa | sort)
              if $pm -y --disablerepo='*' install \"$@\"; then
                return 0
              fi
              if [ \"$(rpm -qa | sort)\" != \"$before\" ]; then
                echo \"offline install of $* failed after changing the installed packages\"
                return 1
              fi
              echo \"::warning::offline install of $* failed in the dependency image; retrying with the distribution repositories\"
            elif [ -e " rpm-ci-image-marker " ]; then
              echo \"::warning::the dependency image lacks packages it lists in " rpm-ci-image-marker "; installing from the distribution repositories\"
            fi
            $pm -y install \"$@\"
          }
"))

(define (rpm-ci-image-ref image-config target)
  (begin
    (define key
      (string-join (list* (hash-ref image-config 'epoch)
                          rpm-ci-image-run
                          (hash-ref target 'container)
                          (rpm-ci-image-packages target))
                   "\n"))
    (define digest (substring (bytes->lower-hex (sha256-bytes (open-input-string key))) 0 16))
    f"{(hash-ref image-config 'image)}:{(hash-ref target 'rpm-system)}-{(hash-ref target 'rpm-arch)}-{digest}"
  ) ; end begin rpm-ci-image-ref
) ; end define rpm-ci-image-ref

;; adds 'image (an image reference, or #f to run in the base container)
(define (rpm-ci-attach-images image-config targets)
  (for/list ([target (in-list targets)])
    (hash-set target 'image
              (and image-config
                   (member (hash-ref target 'rpm-system) (hash-ref image-config 'systems))
                   (rpm-ci-image-ref image-config target)))
  ) ; end for/list target
) ; end define rpm-ci-attach-images

(define (rpm-ci-target-container target)
  (or (hash-ref target 'image #f) (hash-ref target 'container)))

;; one row per image; the base-target list has one entry per system/arch
(define (rpm-ci-dependency-image-matrix-lines base-targets)
  (apply
   string-append
   (for/list ([target (in-list base-targets)]
              #:when (hash-ref target 'image #f))
     f"          - image: {(yaml-single-quote (hash-ref target 'image))}
            base: {(yaml-single-quote (hash-ref target 'container))}
            runner: {(yaml-single-quote (hash-ref target 'runner))}
            packages: {(yaml-single-quote (string-join (rpm-ci-image-packages target) " "))}
"
   ) ; end for/list image target
  ) ; end apply image matrix lines
) ; end define rpm-ci-dependency-image-matrix-lines

(define (rpm-ci-matrix-lines artifact-prefix targets)
  (apply
   string-append
   (for/list ([target (in-list targets)])
     (define id (hash-ref target 'id))
     (define packages (string-join (hash-ref target 'setup-packages) " "))
     f"          - id: {(yaml-single-quote id)}
            rpm_system: {(yaml-single-quote (hash-ref target 'rpm-system))}
            rpm_release: {(yaml-single-quote (hash-ref target 'rpm-release))}
            rpm_arch: {(yaml-single-quote (hash-ref target 'rpm-arch))}
            cache_mode: {(yaml-single-quote (hash-ref target 'cache-mode))}
            package_name: {(yaml-single-quote (hash-ref target 'package-name))}
            runner: {(yaml-single-quote (hash-ref target 'runner))}
            container: {(yaml-single-quote (rpm-ci-target-container target))}
            jobs: {(number->string (hash-ref target 'jobs))}
            artifact_name: {(yaml-single-quote (rpm-ci-target-artifact-name artifact-prefix target))}
            setup_packages: {(yaml-single-quote packages)}
"
   ) ; end for/list matrix target
  ) ; end apply string-append matrix lines
) ; end define rpm-ci-matrix-lines

;; build-rpm matrix: one row per system/arch, naming the artifact of each
;; cache mode (the per-mode targets supply the package name and artifacts)
(define (rpm-ci-pair-matrix-lines artifact-prefix base-targets targets)
  (apply
   string-append
   (for/list ([base (in-list base-targets)])
     (define id (hash-ref base 'id))
     (define modes
       (for/list ([target (in-list targets)]
                  #:when (equal? (hash-ref target 'id) f"{id}-{(hash-ref target 'cache-mode)}"))
         target))
     (unless (equal? (map (lambda (t) (hash-ref t 'cache-mode)) modes) '("cached" "postinstall"))
       (raise-user-error 'rpm-ci-config "~a" f"target {id} must expand to the cached and postinstall modes")
     ) ; end unless both modes
     (define package-name (hash-ref (car modes) 'package-name))
     (unless (andmap (lambda (t) (equal? (hash-ref t 'package-name) package-name)) modes)
       (raise-user-error 'rpm-ci-config "~a" f"target {id}: both cache modes must use one package name")
     ) ; end unless one package name
     (define packages (string-join (hash-ref base 'setup-packages) " "))
     f"          - id: {(yaml-single-quote id)}
            rpm_system: {(yaml-single-quote (hash-ref base 'rpm-system))}
            rpm_release: {(yaml-single-quote (hash-ref base 'rpm-release))}
            rpm_arch: {(yaml-single-quote (hash-ref base 'rpm-arch))}
            package_name: {(yaml-single-quote package-name)}
            runner: {(yaml-single-quote (hash-ref base 'runner))}
            container: {(yaml-single-quote (rpm-ci-target-container base))}
            jobs: {(number->string (hash-ref base 'jobs))}
            artifact_cached: {(yaml-single-quote (rpm-ci-target-artifact-name artifact-prefix (car modes)))}
            artifact_postinstall: {(yaml-single-quote (rpm-ci-target-artifact-name artifact-prefix (cadr modes)))}
            setup_packages: {(yaml-single-quote packages)}
"
   ) ; end for/list system/arch row
  ) ; end apply string-append pair matrix lines
) ; end define rpm-ci-pair-matrix-lines

(define (rpm-ci-transaction-matrix-lines targets)
  (apply
   string-append
   (for/list ([target (in-list targets)])
     f"          - id: {(yaml-single-quote (hash-ref target 'id))}
            rpm_system: {(yaml-single-quote (hash-ref target 'rpm-system))}
            rpm_release: {(yaml-single-quote (hash-ref target 'rpm-release))}
            rpm_arch: {(yaml-single-quote (hash-ref target 'rpm-arch))}
            runner: {(yaml-single-quote (hash-ref target 'runner))}
            container: {(yaml-single-quote (rpm-ci-target-container target))}
"
   ) ; end for/list transaction target
  ) ; end apply transaction matrix lines
) ; end define rpm-ci-transaction-matrix-lines

(define (rpm-ci-workflow-content c config)
  (begin
    (define image-config (rpm-ci-dependency-image-config config))
    (define plain-base-targets (rpm-ci-normalized-targets config))
    (define base-targets (rpm-ci-attach-images image-config plain-base-targets))
    (define targets
      (rpm-ci-attach-images image-config (rpm-ci-targets-with-cache-modes c plain-base-targets)))
    (define images? (for/or ([target (in-list base-targets)]) (and (hash-ref target 'image #f) #t)))
    (define image-matrix-image "${{ matrix.image }}")
    (define image-matrix-base "${{ matrix.base }}")
    (define image-matrix-runner "${{ matrix.runner }}")
    (define image-matrix-packages "${{ matrix.packages }}")
    (define github-actor "${{ github.actor }}")
    (define registry-token "${{ secrets.GITHUB_TOKEN }}")
    ;; rows on a dependency image run in separate -ghcr jobs that log in
    ;; to ghcr; GitHub rejects an empty credentials value, so the other
    ;; rows' jobs carry no credentials key at all
    (define container-credentials
      "      credentials:
        username: ${{ github.actor }}
        password: ${{ secrets.GITHUB_TOKEN }}
")
    (define packages-read "      packages: read\n")
    ;; with a status function the build rows still run when an image job
    ;; failed: rows on that image fail at the container pull, the others
    ;; build as before (publish still needs every row)
    (define build-needs
      "    needs: dependency-images\n    if: ${{ !cancelled() }}\n")
    (define dependency-images-job
      (if images?
          f"  dependency-images:
    name: image {image-matrix-base} {image-matrix-runner}
    strategy:
      fail-fast: false
      matrix:
        include:
{(rpm-ci-dependency-image-matrix-lines base-targets)}    runs-on: {image-matrix-runner}
    permissions:
      contents: read
      packages: write
    steps:
      - name: Build and push the dependency image unless it exists
        shell: bash
        env:
          IMAGE: {image-matrix-image}
          BASE: {image-matrix-base}
          PACKAGES: {image-matrix-packages}
          REGISTRY_USER: {github-actor}
          REGISTRY_TOKEN: {registry-token}
        run: |
          set -euo pipefail
          registry=\"${{IMAGE%%/*}}\"
          printf '%s' \"$REGISTRY_TOKEN\" | docker login \"$registry\" -u \"$REGISTRY_USER\" --password-stdin
          # build only when the registry says the tag does not exist; any
          # other error (auth, rate limit, 5xx) must not overwrite a tag
          # other jobs may already be pulling
          if inspect=$(docker manifest inspect \"$IMAGE\" 2>&1); then
            echo \"$IMAGE already exists\"
            exit 0
          fi
          if ! printf '%s\\n' \"$inspect\" | grep -qiE 'no such manifest|manifest unknown'; then
            printf 'cannot tell whether %s exists:\\n%s\\n' \"$IMAGE\" \"$inspect\"
            exit 1
          fi
          printf '%s\\n' \\
            \"FROM $BASE\" \\
            'ARG PACKAGES' \\
            {(shell-single-quoted rpm-ci-image-run)} \\
            > Dockerfile
          docker build --build-arg PACKAGES=\"$PACKAGES\" -t \"$IMAGE\" - < Dockerfile
          docker push \"$IMAGE\"

"
          ""))
    (define artifact-prefix
      (assert-rpm-ci-artifact-prefix (config-required-string 'rpm-ci-config config 'artifact-prefix)))
    (define release-tag
      (assert-rpm-ci-release-tag (config-required-string 'rpm-ci-config config 'release-tag)))
    (define release-name
      (assert-rpm-ci-release-name (config-required-string 'rpm-ci-config config 'release-name)))
    (define create-release?
      (config-required-boolean 'rpm-ci-config config 'create-release))
    (define matrix-id "${{ matrix.id }}")
    (define matrix-system "${{ matrix.rpm_system }}")
    (define matrix-release "${{ matrix.rpm_release }}")
    (define matrix-arch "${{ matrix.rpm_arch }}")
    (define matrix-package-name "${{ matrix.package_name }}")
    (define matrix-runner "${{ matrix.runner }}")
    (define matrix-container "${{ matrix.container }}")
    (define matrix-jobs "${{ matrix.jobs }}")
    (define matrix-setup-packages "${{ matrix.setup_packages }}")
    (define srpm-rebuild-if "${{ matrix.id == 'el9-x86_64' }}")
    (define token-expr "${{ secrets.GITHUB_TOKEN }}")
    (define github-ref "${{ github.ref }}")
    (define github-sha "${{ github.sha }}")
    (define pages-url "${{ steps.deployment.outputs.page_url }}")
    (define rpm-files-count "${#rpm_files[@]}")
    (define rpm-files-array "\"${rpm_files[@]}\"")
    ;; One job per system/arch builds both variants.  Their %build is the
    ;; same (./configure + make; they differ in %install and the scriptlets),
    ;; so the postinstall package is built with --reuse-build on the tree
    ;; the cached build left.  Measured on fedora:44 aarch64: 42 s instead
    ;; of 225 s, payload equal to a fresh build up to the files that differ
    ;; between any two fresh builds.
    (define (mode-smoke-and-upload mode)
      f"      - name: Install and uninstall smoke test ({mode})
        shell: bash
        env:
          PACKAGE_NAME: {matrix-package-name}
          PACKAGE_VERSION: {(yaml-single-quote (cfg-source-version c))}
          CACHE_MODE: {mode}
        run: |
          set -euo pipefail
          mapfile -t rpm_files < <(find \"$GITHUB_WORKSPACE/artifacts/{mode}\" -maxdepth 1 -name '*.rpm' ! -name '*.src.rpm' -type f | sort)
          if [ \"{rpm-files-count}\" -ne 1 ]; then
            printf 'Expected exactly one RPM, got %s\\n' \"{rpm-files-count}\"
            printf '  %s\\n' {rpm-files-array}
            exit 1
          fi
          if command -v dnf >/dev/null 2>&1; then
            pm=dnf
          elif command -v yum >/dev/null 2>&1; then
            pm=yum
          else
            echo 'dnf or yum is required for RPM install smoke test'
            exit 1
          fi
{rpm-ci-install-local-function}          install_local_rpms \"${{rpm_files[0]}}\"
          rpm -qa | grep -Ei '^(libedit|libedit-devel|editline)' || true
          immutable_cache_root=\"{(cfg-prefix c)}/lib/racket/$PACKAGE_VERSION/compiled-cache\"
          dynamic_cache_root=\"/var/cache/racket/$PACKAGE_VERSION/compiled\"
          if [ \"$CACHE_MODE\" = cached ]; then
            cache_root=\"$immutable_cache_root\"
            [ ! -e \"$dynamic_cache_root\" ] || {{ echo \"cached install left a stale dynamic cache: $dynamic_cache_root\"; exit 1; }}
          else
            cache_root=\"$dynamic_cache_root\"
            if find \"$immutable_cache_root\" -path '*/compiled/*.zo' -type f -print -quit 2>/dev/null | grep -q .; then
              echo \"postinstall payload unexpectedly contains immutable cache files: $immutable_cache_root\"
              exit 1
            fi
          fi
          cache_count=$(find \"$cache_root\" -path '*/compiled/*.zo' 2>/dev/null | wc -l)
          [ \"$cache_count\" -gt 0 ] || {{ echo \"selected compiled cache is empty after RPM install: $cache_root\"; exit 1; }}
          runtime_collects_cache=\"$cache_root{(cfg-prefix c)}/share/racket/collects\"
          runtime_pkgs_cache=\"$cache_root{(cfg-prefix c)}/share/racket/pkgs\"
          find \"$runtime_collects_cache\" -path '*/compiled/*.zo' -type f -print -quit | grep -q . \\
            || {{ echo \"runtime-keyed collects cache is empty after RPM install: $runtime_collects_cache\"; exit 1; }}
          find \"$runtime_pkgs_cache\" -path '*/compiled/*.zo' -type f -print -quit | grep -q . \\
            || {{ echo \"runtime-keyed package cache is empty after RPM install: $runtime_pkgs_cache\"; exit 1; }}
          racket -e '(displayln (version))' | grep -F \"$PACKAGE_VERSION\"
          racket -e '(displayln f\"rpm-ci-ok\")' | grep -F 'rpm-ci-ok'
          racket -e '(require readline/readline) (displayln f\"rpm-readline-ok\")' | grep -F 'rpm-readline-ok'
          racket -e '(require openssl) (unless ssl-available? (error \"openssl collection reports ssl unavailable\")) (void (ssl-make-client-context)) (displayln \"rpm-ssl-ok\")' | grep -F 'rpm-ssl-ok'
          racket -e '(require openssl/libcrypto openssl/libssl) (when (or libcrypto libssl) (error \"crypto must run on the in-tree rktcrypto engine, not on a loaded OpenSSL\")) (displayln \"rpm-rktcrypto-backend-ok\")' | grep -F 'rpm-rktcrypto-backend-ok'
          racket -e '(require db/private/pre) (unless (sqlite3-available?) (error \"core sqlite3 support is unavailable: libsqlite3 did not load\")) (displayln \"rpm-sqlite-ok\")' | grep -F 'rpm-sqlite-ok'
          empty_home=$(mktemp -d)
          HOME=\"$empty_home\" racket -e '(require racket/list racket/match racket/file) (displayln f\"rpm-empty-home-ok\")' | grep -F 'rpm-empty-home-ok'
          rm -rf \"$empty_home\"
          raco pkg show --all >/tmp/raco-pkgs.txt
          rpm -V \"$PACKAGE_NAME\"
          rpm -e \"$PACKAGE_NAME\"
          if rpm -q \"$PACKAGE_NAME\" >/dev/null 2>&1; then
            echo \"Package still installed after rpm -e: $PACKAGE_NAME\"
            exit 1
          fi
          [ ! -d \"$dynamic_cache_root\" ] || {{ echo 'dynamic compiled cache remains after RPM erase'; exit 1; }}
          [ ! -d \"$immutable_cache_root\" ] || {{ echo 'immutable compiled cache remains after RPM erase'; exit 1; }}

      - name: Upload RPM artifact ({mode})
        uses: actions/upload-artifact@v6
        with:
          name: ${{{{ matrix.artifact_{mode} }}}}
          path: artifacts/{mode}/*.rpm
          if-no-files-found: error

")
    (define build-steps
      (string-append
       f"      - name: Build RPM (cached)
        shell: bash
        run: |
          set -euo pipefail
          rm -rf \"$GITHUB_WORKSPACE/artifacts\" \"$GITHUB_WORKSPACE/.build/{matrix-id}\"
          mkdir -p \"$GITHUB_WORKSPACE/artifacts\" \"$GITHUB_WORKSPACE/.build\"
          scripts/build-rpm.sh \\
            --artifact-dir \"$GITHUB_WORKSPACE/artifacts/cached\" \\
            --work-dir \"$GITHUB_WORKSPACE/.build/{matrix-id}\" \\
            --rpm-system \"{matrix-system}\" \\
            --rpm-release \"{matrix-release}\" \\
            --rpm-arch \"{matrix-arch}\" \\
            --prefix {(shell-single-quoted (cfg-prefix c))} \\
            --jobs \"{matrix-jobs}\" \\
            --cache-mode cached \\
            --rpmbuild-arg --noclean

      - name: Build RPM (postinstall, on the cached build tree)
        shell: bash
        run: |
          set -euo pipefail
          scripts/build-rpm.sh \\
            --artifact-dir \"$GITHUB_WORKSPACE/artifacts/postinstall\" \\
            --work-dir \"$GITHUB_WORKSPACE/.build/{matrix-id}\" \\
            --rpm-system \"{matrix-system}\" \\
            --rpm-release \"{matrix-release}\" \\
            --rpm-arch \"{matrix-arch}\" \\
            --prefix {(shell-single-quoted (cfg-prefix c))} \\
            --jobs \"{matrix-jobs}\" \\
            --cache-mode postinstall \\
            --reuse-build

      - name: Rebuild concrete SRPM (cached)
        if: {srpm-rebuild-if}
        shell: bash
        run: |
          set -euo pipefail
          srpm=$(find \"$GITHUB_WORKSPACE/.build/{matrix-id}/rpmbuild/SRPMS\" -maxdepth 1 -name '*.cached.*.src.rpm' -type f -print -quit)
          [ -n \"$srpm\" ] || {{ echo 'matching SRPM was not produced by rpmbuild -ba'; exit 1; }}
          rebuild_root=\"$GITHUB_WORKSPACE/.build/{matrix-id}/srpm-rebuild\"
          mkdir -p \"$rebuild_root/BUILD\" \"$rebuild_root/BUILDROOT\" \"$rebuild_root/RPMS\" \"$rebuild_root/SOURCES\" \"$rebuild_root/SPECS\" \"$rebuild_root/SRPMS\"
          rpmbuild --rebuild --target \"{matrix-arch}\" \\
            --define \"_topdir $rebuild_root\" \\
            --define \"_build_id_links none\" \\
            --define \"_sysconfdir /etc\" \\
            --define \"_smp_mflags -j{matrix-jobs}\" \\
            \"$srpm\"
          rebuilt_rpm=$(find \"$rebuild_root/RPMS\" -name '*.rpm' ! -name '*.src.rpm' -type f -print -quit)
          [ -n \"$rebuilt_rpm\" ] || {{ echo 'SRPM rebuild did not produce a binary RPM'; exit 1; }}
          scripts/verify-rpm.sh \\
            --rpm \"$rebuilt_rpm\" \\
            --rpm-system \"{matrix-system}\" \\
            --rpm-release \"{matrix-release}\" \\
            --rpm-arch \"{matrix-arch}\" \\
            --cache-mode cached

      # only the cached SRPM is rebuilt (6-10 min); the postinstall SRPM
      # must carry the same source and a spec that differs only in the
      # cache-mode lines
      - name: Compare the postinstall SRPM with the cached one
        shell: bash
        run: |
          set -euo pipefail
          srpms=\"$GITHUB_WORKSPACE/.build/{matrix-id}/rpmbuild/SRPMS\"
          check_root=\"$GITHUB_WORKSPACE/.build/{matrix-id}/srpm-compare\"
          for mode in cached postinstall; do
            srpm=$(find \"$srpms\" -maxdepth 1 -name \"*.$mode.*.src.rpm\" -type f -print -quit)
            [ -n \"$srpm\" ] || {{ echo \"no $mode SRPM in $srpms\"; exit 1; }}
            mkdir -p \"$check_root/$mode\"
            rpm -i --define \"_topdir $check_root/$mode\" \"$srpm\"
          done
          diff -r \"$check_root/cached/SOURCES\" \"$check_root/postinstall/SOURCES\"
          changed=$(diff \"$check_root/cached/SPECS/\"*.spec \"$check_root/postinstall/SPECS/\"*.spec | grep -E '^[<>]' || true)
          [ -n \"$changed\" ] || {{ echo 'cached and postinstall SRPM specs are identical'; exit 1; }}
          unexpected=$(printf '%s\\n' \"$changed\" | grep -vE '^[<>] (%global cache_mode |Release: |Provides: [^ ]+\\(cache-mode-)' || true)
          if [ -n \"$unexpected\" ]; then
            printf 'postinstall SRPM spec differs beyond the cache-mode lines:\\n%s\\n' \"$unexpected\"
            exit 1
          fi
          printf '%s\\n' \"$changed\"

"
       (mode-smoke-and-upload "cached")
       (mode-smoke-and-upload "postinstall")))
    (define (rpm-build-job job-id ghcr? group-bases group-targets)
      f"  {job-id}:
    name: build {matrix-system} {matrix-arch}
    strategy:
      fail-fast: false
      matrix:
        include:
{(rpm-ci-pair-matrix-lines artifact-prefix group-bases group-targets)}    runs-on: {matrix-runner}
{(if ghcr? build-needs "")}    container:
      image: {matrix-container}
      options: --user root
{(if ghcr? container-credentials "")}    permissions:
      contents: read
{(if ghcr? packages-read "")}    steps:
      - name: Checkout rpm-racket
        uses: actions/checkout@v6

      - name: Check generated repository layout
        shell: bash
        run: |
          set -euo pipefail
          test -f SPECS/{(rpm-spec-file-name c "cached")}
          test -f SPECS/{(rpm-spec-file-name c "postinstall")}
          test -x scripts/build-rpm.sh
          test -x scripts/verify-rpm.sh
          repo_file={(shell-single-quoted f"{(cfg-package-name c)}-{matrix-system}.repo")}
          test -f \"$repo_file\"
          grep -F {(shell-single-quoted f"[{(cfg-rpm-repo-id c)}-{matrix-system}-cached]")} \"$repo_file\"
          grep -F {(shell-single-quoted f"[{(cfg-rpm-repo-id c)}-{matrix-system}-postinstall]")} \"$repo_file\"
          test ! -d repo

      - name: Check container matches target system
        shell: bash
        run: |
          set -euo pipefail
          expected_ids=''
          expected_version_prefix=''
          case \"{matrix-system}\" in
{(rpm-ci-os-release-case-arms)}            *) echo 'no os-release expectation for rpm system: {matrix-system}'; exit 1 ;;
          esac
          test -r /etc/os-release || {{ echo '/etc/os-release is missing in the build container'; exit 1; }}
          . /etc/os-release
          actual_id=$(printf '%s' \"${{ID:-}}\" | tr '[:upper:]' '[:lower:]')
          id_ok=0
          for candidate in $expected_ids; do
            if [ \"$actual_id\" = \"$candidate\" ]; then
              id_ok=1
            fi
          done
          if [ \"$id_ok\" -ne 1 ]; then
            printf 'container os-release ID %s does not match rpm system {matrix-system} (expected one of: %s)\\n' \"$actual_id\" \"$expected_ids\"
            exit 1
          fi
          case \"${{VERSION_ID:-}}\" in
            \"$expected_version_prefix\"|\"$expected_version_prefix\".*|\"$expected_version_prefix\"-*) ;;
            *) printf 'container os-release VERSION_ID %s does not match rpm system {matrix-system} (expected %s)\\n' \"${{VERSION_ID:-}}\" \"$expected_version_prefix\"; exit 1 ;;
          esac
          printf 'container %s %s matches rpm system {matrix-system}\\n' \"$actual_id\" \"${{VERSION_ID:-}}\"

      - name: Install RPM build dependencies
        shell: bash
        run: |
          set -euo pipefail
          packages=\"{matrix-setup-packages}\"
          [ -n \"$packages\" ] || {{ echo 'matrix setup_packages is empty'; exit 1; }}
          if rpm -q --whatprovides $packages >/dev/null 2>&1; then
            echo 'build dependencies are preinstalled in the container image'
            exit 0
          fi
          if command -v dnf >/dev/null 2>&1; then
            pm=dnf
          elif command -v yum >/dev/null 2>&1; then
            pm=yum
          else
            echo 'dnf or yum is required in the build container'
            exit 1
          fi
          if [ \"{matrix-system}\" = \"el9\" ]; then
            $pm -y install 'dnf-command(config-manager)' || $pm -y install dnf-plugins-core || true
            if command -v dnf >/dev/null 2>&1; then
              dnf config-manager --set-enabled crb || true
            fi
          fi
          install_with_retry() {{
            local attempt
            for attempt in 1 2 3; do
              if $pm -y install \"$@\"; then
                return 0
              fi
              printf 'package install attempt %s/3 failed; cleaning metadata and retrying\\n' \"$attempt\"
              $pm clean all >/dev/null 2>&1 || true
              sleep $((attempt * 15))
            done
            printf 'package install failed after 3 attempts: %s\\n' \"$*\"
            return 1
          }}
          install_with_retry $packages

")
    (define (rpm-transaction-job job-id build-job-id ghcr? group-bases)
      f"  {job-id}:
    name: transactions {matrix-system} {matrix-arch}
    needs: {build-job-id}
    strategy:
      fail-fast: false
      matrix:
        include:
{(rpm-ci-transaction-matrix-lines group-bases)}    runs-on: {matrix-runner}
    container:
      image: {matrix-container}
      options: --user root
{(if ghcr? container-credentials "")}    permissions:
      actions: read
      contents: read
{(if ghcr? packages-read "")}    steps:
      - name: Download both cache modes
        uses: actions/download-artifact@v6
        with:
          pattern: {(yaml-single-quote f"{artifact-prefix}-{matrix-id}-*")}
          path: transaction-assets
          merge-multiple: true

      - name: Install RPM transaction dependencies
        shell: bash
        run: |
          set -euo pipefail
          if command -v dnf >/dev/null 2>&1; then
            pm=dnf
          elif command -v yum >/dev/null 2>&1; then
            pm=yum
          else
            echo 'dnf or yum is required for RPM transaction tests'
            exit 1
          fi
          if rpm -q --whatprovides {(string-join rpm-ci-transaction-packages " ")} >/dev/null 2>&1; then
            echo 'transaction dependencies are preinstalled in the container image'
          else
            $pm -y install {(string-join rpm-ci-transaction-packages " ")}
          fi

      - name: Verify install upgrade downgrade reinstall and erase
        shell: bash
        env:
          PACKAGE_NAME: {(yaml-single-quote (cfg-package-name c))}
          PACKAGE_VERSION: {(yaml-single-quote (cfg-source-version c))}
          RPM_SYSTEM: {matrix-system}
          RPM_RELEASE: {matrix-release}
          RPM_ARCH: {matrix-arch}
        run: |
          set -euo pipefail
          postinstall_rpm=$(find \"$GITHUB_WORKSPACE/transaction-assets\" -type f -name \"*-$RPM_RELEASE.1.postinstall.$RPM_SYSTEM.$RPM_ARCH.rpm\" -print -quit)
          cached_rpm=$(find \"$GITHUB_WORKSPACE/transaction-assets\" -type f -name \"*-$RPM_RELEASE.2.cached.$RPM_SYSTEM.$RPM_ARCH.rpm\" -print -quit)
          [ -n \"$postinstall_rpm\" ] || {{ echo 'postinstall RPM not found'; exit 1; }}
          [ -n \"$cached_rpm\" ] || {{ echo 'cached RPM not found'; exit 1; }}
          if command -v dnf >/dev/null 2>&1; then
            pm=dnf
          elif command -v yum >/dev/null 2>&1; then
            pm=yum
          else
            echo 'dnf or yum is required for RPM transaction tests'
            exit 1
          fi
{rpm-ci-install-local-function}          transaction_repo=\"$GITHUB_WORKSPACE/transaction-repo\"
          mkdir -p \"$transaction_repo/cached\" \"$transaction_repo/postinstall\"
          cp \"$cached_rpm\" \"$transaction_repo/cached/\"
          cp \"$postinstall_rpm\" \"$transaction_repo/postinstall/\"
          createrepo_c \"$transaction_repo/cached\"
          createrepo_c \"$transaction_repo/postinstall\"
          printf '%s\\n' \
            '[racket-transaction-cached]' \
            'name=Racket transaction cached' \
            \"baseurl=file://$transaction_repo/cached\" \
            'enabled=0' \
            'gpgcheck=0' \
            '' \
            '[racket-transaction-postinstall]' \
            'name=Racket transaction postinstall' \
            \"baseurl=file://$transaction_repo/postinstall\" \
            'enabled=0' \
            'gpgcheck=0' \
            > /etc/yum.repos.d/racket-transaction.repo
          dynamic_cache_root=\"/var/cache/racket/$PACKAGE_VERSION/compiled\"
          immutable_cache_root=\"{(cfg-prefix c)}/lib/racket/$PACKAGE_VERSION/compiled-cache\"
          assert_release() {{
            expected=\"$1\"
            actual=$(rpm -q --qf '%{{RELEASE}}' \"$PACKAGE_NAME\")
            [ \"$actual\" = \"$expected\" ] || {{ echo \"expected release $expected, got $actual\"; exit 1; }}
          }}
          assert_cached_runtime() {{
            local empty_home
            empty_home=$(mktemp -d)
            HOME=\"$empty_home\" {(cfg-prefix c)}/bin/racket -e '(require racket/list racket/match) (displayln \"rpm-cached-transaction-ok\")' | grep -F rpm-cached-transaction-ok
            rm -rf \"$empty_home\"
          }}
          legacy_root=\"$GITHUB_WORKSPACE/legacy-rpm\"
          mkdir -p \"$legacy_root/BUILD\" \"$legacy_root/BUILDROOT\" \"$legacy_root/RPMS\" \"$legacy_root/SOURCES\" \"$legacy_root/SPECS\" \"$legacy_root/SRPMS\"
          printf '%s\\n' \
            'Name: racket9-cached' \
            'Version: 9.2.2' \
            \"Release: 6.$RPM_SYSTEM\" \
            'Summary: Legacy split-name migration fixture' \
            'License: MIT' \
            'BuildArch: noarch' \
            'Conflicts: racket9' \
            '%description' \
            'Legacy migration fixture.' \
            '%files' \
            > \"$legacy_root/SPECS/racket9-cached.spec\"
          rpmbuild -bb --define \"_topdir $legacy_root\" \"$legacy_root/SPECS/racket9-cached.spec\"
          legacy_rpm=$(find \"$legacy_root/RPMS\" -name 'racket9-cached-*.rpm' -type f -print -quit)
          [ -n \"$legacy_rpm\" ] || {{ echo 'legacy migration fixture RPM was not built'; exit 1; }}
          rpm -i \"$legacy_rpm\"
          rpm -q racket9-cached
          mkdir -p /var/cache/racket/compiled
          touch /var/cache/racket/compiled/legacy-sentinel
          install_local_rpms \"$postinstall_rpm\"
          [ ! -e \"/root/.local/share/racket/$PACKAGE_VERSION\" ] || {{ echo 'postinstall transaction created a root addon tree'; exit 1; }}
          if [ -n \"${{HOME:-}}\" ]; then
            [ ! -e \"$HOME/.local/share/racket/$PACKAGE_VERSION\" ] || {{ echo 'postinstall transaction created a HOME addon tree'; exit 1; }}
          fi
          [ ! -e /root/.cache/racket/compiled ] || {{ echo 'postinstall transaction created a root compiled cache'; exit 1; }}
          user_compiled_cache=\"${{XDG_CACHE_HOME:-${{HOME:-/root}}/.cache}}/racket/compiled\"
          [ ! -e \"$user_compiled_cache\" ] || {{ echo \"postinstall transaction created a user compiled cache: $user_compiled_cache\"; exit 1; }}
          if rpm -q racket9-cached >/dev/null 2>&1; then
            echo 'legacy racket9-cached was not obsoleted by racket9'
            exit 1
          fi
          [ ! -e /var/cache/racket/compiled ] || {{ echo 'legacy unversioned cache was not removed'; exit 1; }}
          assert_release \"$RPM_RELEASE.1.postinstall.$RPM_SYSTEM\"
          find \"$dynamic_cache_root\" -path '*/compiled/*.zo' -type f -print -quit | grep -q .
          $pm -y --disablerepo='*' --enablerepo=racket-transaction-cached --refresh distro-sync \"$PACKAGE_NAME\"
          assert_release \"$RPM_RELEASE.2.cached.$RPM_SYSTEM\"
          [ ! -e \"$dynamic_cache_root\" ] || {{ echo 'cached upgrade left stale dynamic cache'; exit 1; }}
          find \"$immutable_cache_root\" -path '*/compiled/*.zo' -type f -print -quit | grep -q .
          assert_cached_runtime
          $pm -y --disablerepo='*' --enablerepo=racket-transaction-postinstall --refresh distro-sync \"$PACKAGE_NAME\"
          assert_release \"$RPM_RELEASE.1.postinstall.$RPM_SYSTEM\"
          [ ! -e \"$immutable_cache_root\" ] || {{ echo 'postinstall downgrade left immutable payload cache'; exit 1; }}
          find \"$dynamic_cache_root\" -path '*/compiled/*.zo' -type f -print -quit | grep -q .
          rpm -Uvh --replacepkgs \"$postinstall_rpm\"
          assert_release \"$RPM_RELEASE.1.postinstall.$RPM_SYSTEM\"
          $pm -y --disablerepo='*' --enablerepo=racket-transaction-cached --refresh distro-sync \"$PACKAGE_NAME\"
          assert_release \"$RPM_RELEASE.2.cached.$RPM_SYSTEM\"
          assert_cached_runtime
          rpm -Uvh --replacepkgs \"$cached_rpm\"
          assert_release \"$RPM_RELEASE.2.cached.$RPM_SYSTEM\"
          [ ! -e \"$dynamic_cache_root\" ] || {{ echo 'cached reinstall left stale dynamic cache'; exit 1; }}
          find \"$immutable_cache_root\" -path '*/compiled/*.zo' -type f -print -quit | grep -q .
          assert_cached_runtime
          rpm -V \"$PACKAGE_NAME\"
          rpm -e \"$PACKAGE_NAME\"
          [ ! -e \"$dynamic_cache_root\" ] || {{ echo 'final erase left dynamic cache'; exit 1; }}
          [ ! -e \"$immutable_cache_root\" ] || {{ echo 'final erase left immutable cache'; exit 1; }}
")
    ;; (job suffix, ghcr?) groups; a group without rows gets no jobs
    (define job-groups
      (for*/list ([ghcr? (in-list '(#f #t))]
                  [group-bases (in-value (filter (lambda (t) (eq? ghcr? (and (hash-ref t 'image #f) #t)))
                                                 base-targets))]
                  #:unless (null? group-bases))
        (define ids (map (lambda (t) (hash-ref t 'id)) group-bases))
        (define group-targets
          (filter (lambda (t)
                    (for/or ([id (in-list ids)])
                      (string-prefix? (hash-ref t 'id) (string-append id "-"))))
                  targets))
        (define suffix (if ghcr? "-ghcr" ""))
        (list (string-append "build-rpm" suffix)
              (string-append "test-rpm-transactions" suffix)
              ghcr? group-bases group-targets)
      ) ; end for*/list job groups
    ) ; end define job-groups
    (define build-and-transaction-jobs
      (string-join
       (for/list ([g (in-list job-groups)])
         (define-values (build-id trans-id ghcr? group-bases group-targets) (apply values g))
         (string-append (rpm-build-job build-id ghcr? group-bases group-targets)
                        build-steps
                        (rpm-transaction-job trans-id build-id ghcr? group-bases)))
       "\n"))
    (define publish-needs
      (apply string-append
             (for*/list ([g (in-list job-groups)] [id (in-list (list (car g) (cadr g)))])
               (string-append "      - " id "\n"))))
    f"{(generated-rpm-code-notice "#")}name: rpm build and release

on:
  push:
    branches:
      - main
      - rc
  workflow_dispatch:

permissions:
  contents: read

concurrency:
  group: rpm-build-and-release-{github-ref}
  # a newer push supersedes a run still building the previous state;
  # without this a job hung in dependency installation blocks every
  # later release (release-9.3.13 and 9.3.14 queued behind one for hours)
  cancel-in-progress: true

jobs:
{dependency-images-job}{build-and-transaction-jobs}
  publish-rpm:
    if: github.ref == 'refs/heads/main'
    needs:
{publish-needs}    runs-on: ubuntu-24.04
    permissions:
      actions: read
      contents: write
    steps:
      - name: Checkout rpm-racket
        uses: actions/checkout@v6
        with:
          fetch-depth: 0

      - name: Download RPM artifacts
        uses: actions/download-artifact@v6
        with:
          pattern: {(yaml-single-quote f"{artifact-prefix}-*")}
          path: release-assets
          merge-multiple: true

      - name: Build system-isolated channel repositories
        shell: bash
        env:
          RELEASE_TAG: {(yaml-single-quote release-tag)}
        run: |
          set -euo pipefail
          sudo apt-get update
          sudo apt-get install -y createrepo-c rpm
          site_root=\"$GITHUB_WORKSPACE/pages-site\"
          rm -rf \"$site_root\"
          mkdir -p \"$site_root\"
          cp {(cfg-package-name c)}-*.repo \"$site_root/\"
          mapfile -t rpm_files < <(find \"$GITHUB_WORKSPACE/release-assets\" -maxdepth 2 -name '*.rpm' ! -name '*.src.rpm' -type f | sort)
          [ \"${{#rpm_files[@]}}\" -eq {(number->string (length targets))} ] || {{ echo 'unexpected binary RPM count for repository publication'; exit 1; }}
          for rpm_file in \"${{rpm_files[@]}}\"; do
            release=$(rpm -qp --qf '%{{RELEASE}}' \"$rpm_file\")
            arch=$(rpm -qp --qf '%{{ARCH}}' \"$rpm_file\")
            system=\"${{release##*.}}\"
            case \"$release\" in
              *.2.cached.*) cache_mode=cached ;;
              *.1.postinstall.*) cache_mode=postinstall ;;
              *) echo \"unrecognized cache-mode Release: $release\"; exit 1 ;;
            esac
            case \"$system\" in
              {(string-join rpm-supported-systems "|")}) ;;
              *) echo \"unsupported RPM system in Release: $release\"; exit 1 ;;
            esac
            repo_root=\"$site_root/repo/$cache_mode/$system/$arch\"
            mkdir -p \"$repo_root\"
            cp \"$rpm_file\" \"$repo_root/\"
          done
          release_base=\"$GITHUB_SERVER_URL/$GITHUB_REPOSITORY/releases/download/$RELEASE_TAG/\"
          while IFS= read -r repo_root; do
            createrepo_c --compress-type gz --baseurl \"$release_base\" \"$repo_root\"
            rm -f \"$repo_root\"/*.rpm
            test -s \"$repo_root/repodata/repomd.xml\"
            primary_xml=$(find \"$repo_root/repodata\" -maxdepth 1 -name '*primary.xml.gz' -type f -print -quit)
            [ -n \"$primary_xml\" ] || {{ echo \"primary metadata is missing: $repo_root\"; exit 1; }}
            zgrep -F \"xml:base=\\\"$release_base\\\"\" \"$primary_xml\" >/dev/null || {{ echo \"primary metadata lacks Release base URL: $repo_root\"; exit 1; }}
            zgrep -E 'location .*href=\"[^/]+[.]rpm\"' \"$primary_xml\" >/dev/null || {{ echo \"primary metadata lacks basename-only RPM location: $repo_root\"; exit 1; }}
            if zgrep -E 'location .*href=\"[^\"]*/' \"$primary_xml\" >/dev/null; then
              echo \"primary metadata contains a nested RPM location: $repo_root\"
              exit 1
            fi
          done < <(find \"$site_root/repo\" -type f -name '*.rpm' -exec dirname {{}} \\; | sort -u)
          if find \"$site_root\" -type f -name '*.rpm' -print -quit | grep -q .; then
            echo 'Pages repository must contain metadata only, not RPM payloads'
            exit 1
          fi

      - name: Upload RPM repository Pages artifact
        uses: actions/upload-pages-artifact@v4
        with:
          path: pages-site

      - name: Publish RPM release assets
        shell: bash
        env:
          GH_TOKEN: {token-expr}
          GH_REPO: ${{{{ github.repository }}}}
          RELEASE_TAG: {(yaml-single-quote release-tag)}
          RELEASE_NAME: {(yaml-single-quote release-name)}
          CREATE_RELEASE: {(yaml-single-quote (if create-release? "true" "false"))}
          BUILD_SHA: {github-sha}
          PACKAGE_NAME: {(yaml-single-quote (cfg-package-name c))}
          PACKAGE_VERSION: {(yaml-single-quote (cfg-source-version c))}
          EXPECTED_RPM_COUNT: {(number->string (length targets))}
        run: |
          set -euo pipefail
          command -v gh >/dev/null 2>&1 || {{ echo 'gh CLI is required on the publish runner'; exit 1; }}
          gh --version | sed -n '1,2p'
          gh auth status -h github.com || true
          mapfile -t rpm_files < <(find \"$GITHUB_WORKSPACE/release-assets\" -maxdepth 2 -name '*.rpm' ! -name '*.src.rpm' -type f | sort)
          printf 'Downloaded RPM files (%s):\\n' \"{rpm-files-count}\"
          printf '  %s\\n' {rpm-files-array}
          if [ \"{rpm-files-count}\" -ne \"$EXPECTED_RPM_COUNT\" ]; then
            printf 'Expected %s RPM assets, got %s\\n' \"$EXPECTED_RPM_COUNT\" \"{rpm-files-count}\"
            exit 1
          fi
          declare -A seen
          expected_assets=$(mktemp)
          for rpm_file in \"${{rpm_files[@]}}\"; do
            asset_name=\"${{rpm_file##*/}}\"
            if [ -n \"${{seen[$asset_name]:-}}\" ]; then
              echo \"Duplicate RPM release asset name: $asset_name\"
              exit 1
            fi
            seen[\"$asset_name\"]=1
            printf '%s\\n' \"$asset_name\" >> \"$expected_assets\"
          done
          sort -o \"$expected_assets\" \"$expected_assets\"
          printf 'Release assets before upload for %s:\\n' \"$RELEASE_TAG\"
          gh api \"repos/${{GITHUB_REPOSITORY}}/releases/tags/$RELEASE_TAG\" --jq '.assets[].name' || true
          git fetch --force --tags origin
          tag_exists=false
          if git rev-parse -q --verify \"refs/tags/$RELEASE_TAG^{{commit}}\" >/dev/null; then
            tag_exists=true
            tag_sha=$(git rev-list -n 1 \"refs/tags/$RELEASE_TAG\")
            if [ \"$tag_sha\" != \"$BUILD_SHA\" ]; then
              echo \"Immutable release tag $RELEASE_TAG points to $tag_sha, not current build $BUILD_SHA\"
              exit 1
            fi
          fi
          if gh release view \"$RELEASE_TAG\" --repo \"$GITHUB_REPOSITORY\" >/dev/null 2>&1; then
            [ \"$tag_exists\" = true ] || {{ echo \"release exists without fetched tag: $RELEASE_TAG\"; exit 1; }}
          else
            if [ \"$CREATE_RELEASE\" != true ]; then
              echo \"GitHub release does not exist and create-release is false: $RELEASE_TAG\"
              exit 1
            fi
            if [ \"$tag_exists\" = true ]; then
              gh release create \"$RELEASE_TAG\" --repo \"$GITHUB_REPOSITORY\" --verify-tag --title \"$RELEASE_NAME\" --notes \"Generated RPM artifacts for $PACKAGE_NAME $PACKAGE_VERSION.\"
            else
              gh release create \"$RELEASE_TAG\" --repo \"$GITHUB_REPOSITORY\" --target \"$BUILD_SHA\" --title \"$RELEASE_NAME\" --notes \"Generated RPM artifacts for $PACKAGE_NAME $PACKAGE_VERSION.\"
            fi
          fi
          while IFS=$'\\t' read -r asset_id asset_name; do
            [ -n \"$asset_id\" ] || continue
            if ! grep -Fx \"$asset_name\" \"$expected_assets\" >/dev/null; then
              printf 'Deleting stale release asset: %s\\n' \"$asset_name\"
              gh api --method DELETE \"repos/$GITHUB_REPOSITORY/releases/assets/$asset_id\"
            fi
          done < <(gh api \"repos/$GITHUB_REPOSITORY/releases/tags/$RELEASE_TAG\" --jq '.assets[] | [.id, .name] | @tsv')
          printf 'Uploading RPM files to release %s:\\n' \"$RELEASE_TAG\"
          printf '  %s\\n' {rpm-files-array}
          gh release upload \"$RELEASE_TAG\" --repo \"$GITHUB_REPOSITORY\" {rpm-files-array} --clobber
          printf 'Release assets after upload for %s:\\n' \"$RELEASE_TAG\"
          actual_assets=$(mktemp)
          gh api \"repos/${{GITHUB_REPOSITORY}}/releases/tags/$RELEASE_TAG\" --jq '.assets[].name' | sort | tee \"$actual_assets\"
          diff -u \"$expected_assets\" \"$actual_assets\"

  deploy-rpm-repository:
    if: github.ref == 'refs/heads/main'
    needs: publish-rpm
    runs-on: ubuntu-24.04
    permissions:
      pages: write
      id-token: write
    environment:
      name: github-pages
      url: {pages-url}
    steps:
      - name: Deploy RPM repository to GitHub Pages
        id: deployment
        uses: actions/deploy-pages@v4
"
  ) ; end begin rpm-ci-workflow-content
) ; end define rpm-ci-workflow-content

(define (assert-rpm-ci-workflow-replaceable! path)
  (begin
    (when (file-exists? path)
      (define content (file->string path))
      (unless (string-contains? content generated-rpm-repo-notice-marker)
        (raise-user-error 'write-rpm-ci-workflow! "~a"
                          f"refusing to overwrite workflow without generated marker: {(clean-path-string path)}")
      ) ; end unless generated marker present
    ) ; end when workflow exists
  ) ; end begin assert-rpm-ci-workflow-replaceable!
) ; end define assert-rpm-ci-workflow-replaceable!

(define main-ref-gate "github.ref == 'refs/heads/main'")

;; The body of job `job` in a generated workflow: the lines after
;; `  job:` up to the next two-space-indented key.
(define (workflow-job-text who content job)
  (begin
    (define start
      (regexp-match-positions (pregexp (string-append "(?m:^  " (regexp-quote job) ":$)")) content))
    (unless start
      (raise-user-error who "~a" f"workflow has no job {job}")
    ) ; end unless job found
    (define body-start (cdar start))
    (define next (regexp-match-positions #px"(?m:^  [A-Za-z0-9_-]+:$)" content body-start))
    (substring content body-start (if next (caar next) (string-length content)))
  ) ; end begin workflow-job-text
) ; end define workflow-job-text

;; Downstream workflows also run on the `rc` branch; every job that
;; publishes must carry its own `if:` that admits only refs/heads/main,
;; or a candidate would create the final release tag early.
(define (assert-jobs-gated-to-main! who content jobs)
  (for ([job (in-list jobs)])
    (define body (workflow-job-text who content job))
    (unless (for/or ([line (in-list (string-split body "\n"))])
              (and (regexp-match? #px"^    if: " line)
                   (string-contains? line main-ref-gate)))
      (raise-user-error who "~a" f"job {job} is not gated to refs/heads/main")
    ) ; end unless job gated
  ) ; end for publishing job
) ; end define assert-jobs-gated-to-main!

(define (validate-rpm-ci-workflow! c config path)
  (begin
    (validate-yaml! c path)
    (define content (file->string path))
    (define targets (rpm-ci-targets-with-cache-modes c (rpm-ci-normalized-targets config)))
    (define artifact-prefix
      (assert-rpm-ci-artifact-prefix (config-required-string 'rpm-ci-config config 'artifact-prefix)))
    (for ([needle (in-list (list "name: rpm build and release"
                                 generated-rpm-repo-notice-marker
                                 "push:"
                                 "workflow_dispatch:"
                                 "publish-rpm:"
                                 "      - rc\n"
                                 "    if: github.ref == 'refs/heads/main'\n"
                                 "deploy-rpm-repository:"
                                 "scripts/build-rpm.sh"
                                 "scripts/verify-rpm.sh"
                                 "repo_file="
                                 f"[{(cfg-rpm-repo-id c)}-"
                                 "-cached]"
                                 "-postinstall]"
                                 "Rebuild concrete SRPM"
                                 "rpmbuild --rebuild"
                                 "matching SRPM was not produced by rpmbuild -ba"
                                 "--reuse-build"
                                 "Compare the postinstall SRPM with the cached one"
                                 "package_name:"
                                 "--cache-mode cached"
                                 "--cache-mode postinstall"
                                 "actions/checkout@v6"
                                 "actions/upload-artifact@v6"
                                 "actions/download-artifact@v6"
                                 "actions/upload-pages-artifact@v4"
                                 "actions/deploy-pages@v4"
                                 "Install RPM transaction dependencies"
                                 "$pm -y install createrepo_c findutils rpm-build"
                                 "Build system-isolated channel repositories"
                                 "createrepo_c"
                                 "pages: write"
                                 "id-token: write"
                                 "name: github-pages"
                                 "GH_REPO:"
                                 "gh release upload"
                                 "Deleting stale release asset"
                                 "Immutable release tag"
                                 "--target \"$BUILD_SHA\""
                                 "cancel-in-progress: true"
                                 "primary metadata lacks Release base URL"
                                 "Pages repository must contain metadata only"
                                 "diff -u \"$expected_assets\" \"$actual_assets\""
                                 "--repo \"$GITHUB_REPOSITORY\""
                                 "contents: write"
                                 "Downloaded RPM files"
                                 "Release assets before upload"
                                 "Release assets after upload"
                                 "dnf-command(config-manager)"
                                 "config-manager --set-enabled crb"
                                 "install_local_rpms \"${rpm_files[0]}\""
                                 "install_local_rpms \"$postinstall_rpm\""
                                 rpm-ci-install-local-function
                                 "rpm -qa | grep -Ei"
                                 "selected compiled cache is empty after RPM install"
                                 "runtime-keyed collects cache is empty after RPM install"
                                 "runtime-keyed package cache is empty after RPM install"
                                 "cached install left a stale dynamic cache"
                                 "postinstall payload unexpectedly contains immutable cache files"
                                 "rpm-empty-home-ok"
                                 "--enablerepo=racket-transaction-postinstall --refresh distro-sync"
                                 "rpm -Uvh --replacepkgs"
                                 "cached upgrade left stale dynamic cache"
                                 "cached reinstall left stale dynamic cache"
                                 "postinstall downgrade left immutable payload cache"
                                 "legacy racket9-cached was not obsoleted by racket9"
                                 "legacy unversioned cache was not removed"
                                 "postinstall transaction created a root addon tree"
                                 "postinstall transaction created a HOME addon tree"
                                 "postinstall transaction created a root compiled cache"
                                 "postinstall transaction created a user compiled cache"
                                 "dynamic compiled cache remains after RPM erase"
                                 "immutable compiled cache remains after RPM erase"
                                 "rpm -V \"$PACKAGE_NAME\""
                                 "racket -e '(displayln f\"rpm-ci-ok\")'"
                                 "racket -e '(require readline/readline) (displayln f\"rpm-readline-ok\")'"
                                 "Check container matches target system"
                                 "does not match rpm system"
                                 ". /etc/os-release"
                                 "install_with_retry $packages"
                                 "package install failed after 3 attempts"
                                 "rpm-ssl-ok"
                                 "rpm-rktcrypto-backend-ok"
                                 "rpm-sqlite-ok"
                                 "crypto must run on the in-tree rktcrypto engine, not on a loaded OpenSSL"
                                 "core sqlite3 support is unavailable"
                                 "EXPECTED_RPM_COUNT:"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-rpm-ci-workflow! "~a" f"RPM CI workflow missing: {needle}")
      ) ; end unless workflow contains required needle
    ) ; end for workflow needle
    (for ([target (in-list targets)])
      (for ([needle (in-list (list (hash-ref target 'id)
                                   (hash-ref target 'rpm-system)
                                   (hash-ref target 'rpm-arch)
                                   (hash-ref target 'cache-mode)
                                   (hash-ref target 'package-name)
                                   (hash-ref target 'runner)
                                   (hash-ref target 'container)
                                   (rpm-ci-target-artifact-name artifact-prefix target)))])
        (unless (string-contains? content needle)
          (raise-user-error 'validate-rpm-ci-workflow! "~a" f"RPM CI workflow missing target field: {needle}")
        ) ; end unless workflow contains target needle
      ) ; end for target needle
    ) ; end for target
    ;; rows without a dependency image run in the plain jobs; a config
    ;; with every row on an image has none
    (define plain-rows?
      (for/or ([t (in-list (rpm-ci-attach-images (rpm-ci-dependency-image-config config)
                                                 (rpm-ci-normalized-targets config)))])
        (not (hash-ref t 'image #f))))
    (when plain-rows?
      (for ([needle (in-list (list "  build-rpm:\n"
                                   "  test-rpm-transactions:\n"
                                   "      - build-rpm\n"
                                   "      - test-rpm-transactions\n"))])
        (unless (string-contains? content needle)
          (raise-user-error 'validate-rpm-ci-workflow! "~a" f"RPM CI workflow missing plain job: {needle}")
        ) ; end unless plain job needle
      ) ; end for plain job needle
    ) ; end when plain rows
    ;; every install of a built RPM goes through install_local_rpms
    (for ([bypass (in-list '("$pm -y install \"${rpm_files" "$pm -y install \"$postinstall_rpm"))])
      (when (string-contains? content bypass)
        (raise-user-error 'validate-rpm-ci-workflow! "~a" f"RPM CI workflow installs a built RPM without install_local_rpms: {bypass}")
      ) ; end when bypass
    ) ; end for bypass
    ;; GitHub rejects the whole job when a credentials value is empty
    (for ([stale (in-list '("matrix.ghcr" "|| ''"))])
      (when (string-contains? content stale)
        (raise-user-error 'validate-rpm-ci-workflow! "~a" f"RPM CI workflow has per-row registry credentials: {stale}")
      ) ; end when per-row credentials
    ) ; end for per-row credentials
    (when (rpm-ci-dependency-image-config config)
      (for ([needle (in-list (list "  dependency-images:\n"
                                   "  build-rpm-ghcr:\n"
                                   "  test-rpm-transactions-ghcr:\n"
                                   "    needs: build-rpm-ghcr\n"
                                   "      - build-rpm-ghcr\n"
                                   "      - test-rpm-transactions-ghcr\n"
                                   "    needs: dependency-images\n"
                                   "      packages: write\n"
                                   "      packages: read\n"
                                   "      credentials:\n        username: ${{ github.actor }}\n"
                                   "rpm -q --whatprovides"
                                   (shell-single-quoted rpm-ci-image-run)))])
        (unless (string-contains? content needle)
          (raise-user-error 'validate-rpm-ci-workflow! "~a" f"RPM CI workflow missing image plumbing: {needle}")
        ) ; end unless image needle
      ) ; end for image needle
    ) ; end when images configured
    (for ([mode (in-list '("cached" "postinstall"))])
      (define upload (string-append "          name: ${{ matrix.artifact_" mode " }}\n"))
      (unless (string-contains? content upload)
        (raise-user-error 'validate-rpm-ci-workflow! "~a" f"RPM CI workflow does not upload the {mode} artifact by its matrix name")
      ) ; end unless upload
    ) ; end for mode upload
    (assert-jobs-gated-to-main! 'validate-rpm-ci-workflow! content
                                '("publish-rpm" "deploy-rpm-repository"))
    (when (string-contains? content "${ matrix")
      (raise-user-error 'validate-rpm-ci-workflow!
                        "RPM CI workflow contains a malformed GitHub expression"))
  ) ; end begin validate-rpm-ci-workflow!
) ; end define validate-rpm-ci-workflow!

(define (write-rpm-ci-workflow! c config)
  (begin
    (assert-rpm-repo-root! c #:write? #t)
    (assert-executable 'write-rpm-ci-workflow! (cfg-ruby-bin c))
    (define workflow-path (rpm-ci-workflow-path c))
    (assert-rpm-ci-workflow-replaceable! workflow-path)
    (make-directory* (rpm-workflows-dir c))
    (write-text-file! workflow-path (rpm-ci-workflow-content c config))
    (validate-rpm-ci-workflow! c config workflow-path)
    (println/flush f"Generated RPM CI workflow: {(clean-path-string workflow-path)}")
  ) ; end begin write-rpm-ci-workflow!
) ; end define write-rpm-ci-workflow!

(define (print-rpm-ci-dry-run-plan! c config)
  (begin
    (assert-rpm-repo-root! c #:write? #f)
    (define workflow-path (rpm-ci-workflow-path c))
    (define targets (rpm-ci-targets-with-cache-modes c (rpm-ci-normalized-targets config)))
    (println/flush f"Would read RPM CI config: {(clean-path-string (cfg-rpm-ci-config c))}")
    (println/flush f"Would generate RPM CI workflow: {(clean-path-string workflow-path)}")
    (println/flush f"Would validate RPM CI workflow YAML with: {(cfg-ruby-bin c)}")
    (println/flush f"Would configure RPM CI target count: {(number->string (length targets))}")
    (for ([target (in-list targets)])
      (println/flush
       f"  - {(hash-ref target 'rpm-system)} {(hash-ref target 'rpm-arch)} {(hash-ref target 'cache-mode)} as {(hash-ref target 'package-name)} on {(hash-ref target 'runner)} in {(hash-ref target 'container)}")
    ) ; end for target
  ) ; end begin print-rpm-ci-dry-run-plan!
) ; end define print-rpm-ci-dry-run-plan!

(define (build-rpm-ci! c)
  (begin
    (define config (read-rpm-ci-config c))
    (if (cfg-dry-run? c)
        (print-rpm-ci-dry-run-plan! c config)
        (write-rpm-ci-workflow! c config))
  ) ; end begin build-rpm-ci!
) ; end define build-rpm-ci!

(define (deb-workflows-dir c)
  (build-path (cfg-deb-repo-root c) ".github" "workflows"))

(define (deb-ci-workflow-path c)
  (build-path (deb-workflows-dir c) "build-deb.yml"))

(define (generated-deb-code-notice comment-prefix)
  f"{comment-prefix} {generated-deb-repo-notice-marker}
{comment-prefix} Source of truth: {(generated-source-root)}
{comment-prefix} Humans and LLM agents must change package-racket and regenerate; manual deb-racket edits are not production-safe.

")

(define (assert-deb-ci-id value)
  (begin
    (assert-single-line-string 'deb-ci-config 'id value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.+-]+$" value)
      (raise-user-error 'deb-ci-config "~a"
                        f"target id must contain only letters, digits, _, ., +, or -: {value}")
    ) ; end unless safe target id
    value
  ) ; end begin assert-deb-ci-id
) ; end define assert-deb-ci-id

(define (assert-deb-ci-runner value)
  (begin
    (assert-single-line-string 'deb-ci-config 'runner value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.:-]+$" value)
      (raise-user-error 'deb-ci-config "~a"
                        f"runner must contain only letters, digits, _, ., :, or -: {value}")
    ) ; end unless safe runner
    value
  ) ; end begin assert-deb-ci-runner
) ; end define assert-deb-ci-runner

(define (assert-deb-ci-container value)
  (begin
    (assert-single-line-string 'deb-ci-config 'container value)
    (unless (regexp-match? #px"^[A-Za-z0-9._/:@-]+$" value)
      (raise-user-error 'deb-ci-config "~a"
                        f"container must contain only image-reference characters: {value}")
    ) ; end unless safe container
    value
  ) ; end begin assert-deb-ci-container
) ; end define assert-deb-ci-container

(define (assert-deb-ci-package value)
  (begin
    (assert-single-line-string 'deb-ci-config 'setup-packages value)
    (unless (regexp-match? #px"^[A-Za-z0-9._+:@/-]+$" value)
      (raise-user-error 'deb-ci-config "~a"
                        f"setup package contains unsupported characters: {value}")
    ) ; end unless safe package
    value
  ) ; end begin assert-deb-ci-package
) ; end define assert-deb-ci-package

(define (assert-deb-ci-artifact-prefix value)
  (begin
    (assert-single-line-string 'deb-ci-config 'artifact-prefix value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.+-]+$" value)
      (raise-user-error 'deb-ci-config "~a"
                        f"artifact-prefix must contain only letters, digits, _, ., +, or -: {value}")
    ) ; end unless safe artifact prefix
    value
  ) ; end begin assert-deb-ci-artifact-prefix
) ; end define assert-deb-ci-artifact-prefix

(define (assert-deb-ci-release-tag value)
  (begin
    (assert-single-line-string 'deb-ci-config 'release-tag value)
    (unless (regexp-match? #px"^[A-Za-z0-9._/-]+$" value)
      (raise-user-error 'deb-ci-config "~a"
                        f"release-tag must contain only letters, digits, _, ., /, or -: {value}")
    ) ; end unless safe release tag
    value
  ) ; end begin assert-deb-ci-release-tag
) ; end define assert-deb-ci-release-tag

(define (assert-deb-ci-release-name value)
  (assert-single-line-string 'deb-ci-config 'release-name value))

(define (deb-ci-normalize-target target)
  (begin
    (unless (hash? target)
      (raise-user-error 'deb-ci-config "each target must be a hash")
    ) ; end unless target hash
    (define id
      (assert-deb-ci-id (config-required-string 'deb-ci-config target 'id)))
    (define system
      (assert-deb-system (config-required-string 'deb-ci-config target 'deb-system)))
    (define release
      (assert-deb-release (config-required-string 'deb-ci-config target 'deb-release)))
    (define arch
      (normalize-deb-arch (config-required-string 'deb-ci-config target 'deb-arch)))
    (define runner
      (assert-deb-ci-runner (config-required-string 'deb-ci-config target 'runner)))
    (define container
      (assert-deb-ci-container (config-required-string 'deb-ci-config target 'container)))
    (define packages
      (config-required-list 'deb-ci-config target 'setup-packages))
    (when (null? packages)
      (raise-user-error 'deb-ci-config "~a" f"target {id} setup-packages must not be empty")
    ) ; end when empty setup packages
    (for ([pkg (in-list packages)])
      (unless (string? pkg)
        (raise-user-error 'deb-ci-config "~a" f"target {id} setup-packages must contain only strings")
      ) ; end unless package string
      (assert-deb-ci-package pkg)
    ) ; end for setup package
    (define jobs
      (required-config-positive-integer target 'jobs))
    (hash 'id id
          'deb-system system
          'deb-release release
          'deb-arch arch
          'runner runner
          'container container
          'setup-packages packages
          'jobs jobs)
  ) ; end begin deb-ci-normalize-target
) ; end define deb-ci-normalize-target

(define (deb-ci-target-artifact-name artifact-prefix target)
  f"{artifact-prefix}-{(hash-ref target 'id)}")

(define (deb-ci-normalized-targets config)
  (begin
    (define raw-targets (config-required-list 'deb-ci-config config 'targets))
    (when (null? raw-targets)
      (raise-user-error 'deb-ci-config "targets must not be empty")
    ) ; end when no targets
    (define targets (map deb-ci-normalize-target raw-targets))
    (define ids (map (lambda (target) (hash-ref target 'id)) targets))
    (unless (= (length ids) (length (remove-duplicates ids string=?)))
      (raise-user-error 'deb-ci-config "target ids must be unique")
    ) ; end unless unique target ids
    targets
  ) ; end begin deb-ci-normalized-targets
) ; end define deb-ci-normalized-targets

(define (validate-deb-ci-config! config)
  (begin
    (assert-deb-ci-release-tag (config-required-string 'deb-ci-config config 'release-tag))
    (assert-deb-ci-release-name (config-required-string 'deb-ci-config config 'release-name))
    (assert-deb-ci-artifact-prefix (config-required-string 'deb-ci-config config 'artifact-prefix))
    (config-required-boolean 'deb-ci-config config 'create-release)
    (deb-ci-normalized-targets config)
    (void)
  ) ; end begin validate-deb-ci-config!
) ; end define validate-deb-ci-config!

(define (read-deb-ci-config c)
  (begin
    (define path (cfg-deb-ci-config c))
    (define config (read-rktd-hash 'deb-ci-config path))
    (validate-deb-ci-config! config)
    config
  ) ; end begin read-deb-ci-config
) ; end define read-deb-ci-config

(define (deb-ci-matrix-lines artifact-prefix targets)
  (apply
   string-append
   (for/list ([target (in-list targets)])
     (define id (hash-ref target 'id))
     (define packages (string-join (hash-ref target 'setup-packages) " "))
     f"          - id: {(yaml-single-quote id)}
            deb_system: {(yaml-single-quote (hash-ref target 'deb-system))}
            deb_release: {(yaml-single-quote (hash-ref target 'deb-release))}
            deb_arch: {(yaml-single-quote (hash-ref target 'deb-arch))}
            cache_mode: {(yaml-single-quote (hash-ref target 'cache-mode))}
            package_name: {(yaml-single-quote (hash-ref target 'package-name))}
            runner: {(yaml-single-quote (hash-ref target 'runner))}
            container: {(yaml-single-quote (hash-ref target 'container))}
            jobs: {(number->string (hash-ref target 'jobs))}
            artifact_name: {(yaml-single-quote (deb-ci-target-artifact-name artifact-prefix target))}
            setup_packages: {(yaml-single-quote packages)}
"
   ) ; end for/list matrix target
  ) ; end apply string-append matrix lines
) ; end define deb-ci-matrix-lines

;; build-deb matrix: one row per system/arch, naming the artifact of each
;; cache mode
(define (deb-ci-pair-matrix-lines artifact-prefix base-targets targets)
  (apply
   string-append
   (for/list ([base (in-list base-targets)])
     (define id (hash-ref base 'id))
     (define modes
       (for/list ([target (in-list targets)]
                  #:when (equal? (hash-ref target 'id) f"{id}-{(hash-ref target 'cache-mode)}"))
         target))
     (unless (equal? (sort (map (lambda (t) (hash-ref t 'cache-mode)) modes) string<?)
                     '("cached" "postinstall"))
       (raise-user-error 'deb-ci-config "~a" f"target {id} must expand to the cached and postinstall modes")
     ) ; end unless both modes
     (define (mode-target mode)
       (findf (lambda (t) (equal? (hash-ref t 'cache-mode) mode)) modes))
     (define package-name (hash-ref (car modes) 'package-name))
     (unless (andmap (lambda (t) (equal? (hash-ref t 'package-name) package-name)) modes)
       (raise-user-error 'deb-ci-config "~a" f"target {id}: both cache modes must use one package name")
     ) ; end unless one package name
     (define packages (string-join (hash-ref base 'setup-packages) " "))
     f"          - id: {(yaml-single-quote id)}
            deb_system: {(yaml-single-quote (hash-ref base 'deb-system))}
            deb_release: {(yaml-single-quote (hash-ref base 'deb-release))}
            deb_arch: {(yaml-single-quote (hash-ref base 'deb-arch))}
            package_name: {(yaml-single-quote package-name)}
            runner: {(yaml-single-quote (hash-ref base 'runner))}
            container: {(yaml-single-quote (hash-ref base 'container))}
            jobs: {(number->string (hash-ref base 'jobs))}
            artifact_cached: {(yaml-single-quote (deb-ci-target-artifact-name artifact-prefix (mode-target "cached")))}
            artifact_postinstall: {(yaml-single-quote (deb-ci-target-artifact-name artifact-prefix (mode-target "postinstall")))}
            setup_packages: {(yaml-single-quote packages)}
"
   ) ; end for/list system/arch row
  ) ; end apply string-append pair matrix lines
) ; end define deb-ci-pair-matrix-lines

(define (deb-ci-workflow-content c config)
  (begin
    (define base-targets (deb-ci-normalized-targets config))
    (define targets (ci-targets-with-cache-modes c base-targets))
    (define artifact-prefix
      (assert-deb-ci-artifact-prefix (config-required-string 'deb-ci-config config 'artifact-prefix)))
    (define release-tag
      (assert-deb-ci-release-tag (config-required-string 'deb-ci-config config 'release-tag)))
    (define release-name
      (assert-deb-ci-release-name (config-required-string 'deb-ci-config config 'release-name)))
    (define create-release?
      (config-required-boolean 'deb-ci-config config 'create-release))
    (define matrix-system "${{ matrix.deb_system }}")
    (define matrix-release "${{ matrix.deb_release }}")
    (define matrix-arch "${{ matrix.deb_arch }}")
    (define matrix-package-name "${{ matrix.package_name }}")
    (define matrix-runner "${{ matrix.runner }}")
    (define matrix-container "${{ matrix.container }}")
    (define matrix-jobs "${{ matrix.jobs }}")
    (define matrix-id "${{ matrix.id }}")
    (define matrix-setup-packages "${{ matrix.setup_packages }}")
    (define token-expr "${{ secrets.GITHUB_TOKEN }}")
    (define deb-files-count "${#deb_files[@]}")
    (define deb-files-array "\"${deb_files[@]}\"")
    ;; One job per system/arch builds both variants: the postinstall
    ;; package is made with --reuse-build from the tree the cached build
    ;; compiled (configure + make are the same for both).
    (define (mode-smoke-and-upload mode)
      f"      - name: Install and uninstall smoke test ({mode})
        shell: bash
        env:
          DEBIAN_FRONTEND: noninteractive
          PACKAGE_NAME: {matrix-package-name}
          PACKAGE_VERSION: {(yaml-single-quote (cfg-source-version c))}
        run: |
          set -euo pipefail
          smoke_step() {{ printf 'DEB smoke: %s\\n' \"$1\"; }}
          mapfile -t deb_files < <(find \"$GITHUB_WORKSPACE/artifacts/{mode}\" -maxdepth 1 -name '*.deb' -type f | sort)
          if [ \"{deb-files-count}\" -ne 1 ]; then
            printf 'Expected exactly one DEB, got %s\\n' \"{deb-files-count}\"
            printf '  %s\\n' {deb-files-array}
            exit 1
          fi
          smoke_step 'apt install package'
          apt-get install -y \"${{deb_files[0]}}\"
          smoke_step 'dpkg package status'
          dpkg -s \"$PACKAGE_NAME\" >/dev/null
          smoke_step 'system compiled cache count'
          cache_count=$(find /var/cache/racket/compiled -path '*/compiled/*.zo' 2>/dev/null | wc -l)
          [ \"$cache_count\" -gt 0 ] || {{ echo 'system compiled cache is empty after DEB install'; exit 1; }}
          runtime_collects_cache=\"/var/cache/racket/compiled{(cfg-prefix c)}/share/racket/collects\"
          runtime_pkgs_cache=\"/var/cache/racket/compiled{(cfg-prefix c)}/share/racket/pkgs\"
          smoke_step 'runtime-keyed collects cache'
          find \"$runtime_collects_cache\" -path '*/compiled/*.zo' -type f -print -quit 2>/dev/null | grep -q . \\
            || {{ echo \"runtime-keyed collects cache is empty after DEB install: $runtime_collects_cache\"; exit 1; }}
          smoke_step 'runtime-keyed package cache'
          find \"$runtime_pkgs_cache\" -path '*/compiled/*.zo' -type f -print -quit 2>/dev/null | grep -q . \\
            || {{ echo \"runtime-keyed package cache is empty after DEB install: $runtime_pkgs_cache\"; exit 1; }}
          smoke_step 'racket version'
          racket -e '(displayln (version))' | grep -F \"$PACKAGE_VERSION\"
          smoke_step 'racket f-string'
          racket -e '(displayln f\"deb-ci-ok\")' | grep -F 'deb-ci-ok'
          smoke_step 'readline package'
          racket -e '(require readline/readline) (displayln f\"deb-readline-ok\")' | grep -F 'deb-readline-ok'
          smoke_step 'fresh HOME racket libraries'
          empty_home=$(mktemp -d)
          HOME=\"$empty_home\" racket -e '(require racket/list racket/match racket/file) (displayln f\"deb-empty-home-ok\")' | grep -F 'deb-empty-home-ok'
          rm -rf \"$empty_home\"
          smoke_step 'raco package database'
          raco pkg show --all >/tmp/raco-pkgs.txt
          smoke_step 'apt purge package'
          apt-get purge -y \"$PACKAGE_NAME\"
          smoke_step 'dpkg package absent after purge'
          if dpkg -s \"$PACKAGE_NAME\" >/dev/null 2>&1; then
            echo \"Package still installed after apt-get purge: $PACKAGE_NAME\"
            dpkg -s \"$PACKAGE_NAME\" || true
            exit 1
          fi
          smoke_step 'system compiled cache removed after purge'
          [ ! -d /var/cache/racket/compiled ] || {{ echo 'system compiled cache remains after DEB purge'; find /var/cache/racket/compiled -maxdepth 5 -print; exit 1; }}

      - name: Upload DEB artifact ({mode})
        uses: actions/upload-artifact@v6
        with:
          name: ${{{{ matrix.artifact_{mode} }}}}
          path: artifacts/{mode}/*.deb
          if-no-files-found: error

")
    (define build-steps
      (string-append
       f"      - name: Build DEB (cached)
        shell: bash
        run: |
          set -euo pipefail
          rm -rf \"$GITHUB_WORKSPACE/artifacts\" \"$GITHUB_WORKSPACE/.build/{matrix-id}\"
          mkdir -p \"$GITHUB_WORKSPACE/artifacts\" \"$GITHUB_WORKSPACE/.build\"
          scripts/build-deb.sh \\
            --artifact-dir \"$GITHUB_WORKSPACE/artifacts/cached\" \\
            --work-dir \"$GITHUB_WORKSPACE/.build/{matrix-id}\" \\
            --deb-system \"{matrix-system}\" \\
            --deb-release \"{matrix-release}\" \\
            --deb-arch \"{matrix-arch}\" \\
            --prefix {(shell-single-quoted (cfg-prefix c))} \\
            --jobs \"{matrix-jobs}\" \\
            --cache-mode cached

      - name: Build DEB (postinstall, on the cached build tree)
        shell: bash
        run: |
          set -euo pipefail
          scripts/build-deb.sh \\
            --artifact-dir \"$GITHUB_WORKSPACE/artifacts/postinstall\" \\
            --work-dir \"$GITHUB_WORKSPACE/.build/{matrix-id}\" \\
            --deb-system \"{matrix-system}\" \\
            --deb-release \"{matrix-release}\" \\
            --deb-arch \"{matrix-arch}\" \\
            --prefix {(shell-single-quoted (cfg-prefix c))} \\
            --jobs \"{matrix-jobs}\" \\
            --cache-mode postinstall \\
            --reuse-build

"
       (mode-smoke-and-upload "cached")
       (mode-smoke-and-upload "postinstall")))
    f"{(generated-deb-code-notice "#")}name: deb build and release

on:
  push:
    branches:
      - main
      - rc
  workflow_dispatch:

permissions:
  contents: read

jobs:
  build-deb:
    name: build {matrix-system} {matrix-arch}
    strategy:
      fail-fast: false
      matrix:
        include:
{(deb-ci-pair-matrix-lines artifact-prefix base-targets targets)}    runs-on: {matrix-runner}
    container:
      image: {matrix-container}
      options: --user root
    permissions:
      contents: read
    steps:
      - name: Checkout deb-racket
        uses: actions/checkout@v6

      - name: Check generated repository layout
        shell: bash
        run: |
          set -euo pipefail
          test -x scripts/build-deb.sh
          test -x scripts/verify-deb.sh
          test -f SOURCES/.gitkeep

      - name: Install Debian build dependencies
        shell: bash
        env:
          DEBIAN_FRONTEND: noninteractive
        run: |
          set -euo pipefail
          packages=\"{matrix-setup-packages}\"
          [ -n \"$packages\" ] || {{ echo 'matrix setup_packages is empty'; exit 1; }}
          apt-get update
          apt-get install -y --no-install-recommends $packages

{build-steps}  publish-deb:
    if: github.ref == 'refs/heads/main'
    needs: build-deb
    runs-on: ubuntu-24.04
    permissions:
      actions: read
      contents: write
    steps:
      - name: Download DEB artifacts
        uses: actions/download-artifact@v6
        with:
          pattern: {(yaml-single-quote f"{artifact-prefix}-*")}
          path: release-assets
          merge-multiple: true

      - name: Publish DEB release assets
        shell: bash
        env:
          GH_TOKEN: {token-expr}
          GH_REPO: ${{{{ github.repository }}}}
          RELEASE_TAG: {(yaml-single-quote release-tag)}
          RELEASE_NAME: {(yaml-single-quote release-name)}
          CREATE_RELEASE: {(yaml-single-quote (if create-release? "true" "false"))}
          PACKAGE_NAME: {(yaml-single-quote (cfg-package-name c))}
          PACKAGE_VERSION: {(yaml-single-quote (cfg-source-version c))}
          EXPECTED_DEB_COUNT: {(number->string (length targets))}
        run: |
          set -euo pipefail
          command -v gh >/dev/null 2>&1 || {{ echo 'gh CLI is required on the publish runner'; exit 1; }}
          gh --version | sed -n '1,2p'
          gh auth status -h github.com || true
          mapfile -t deb_files < <(find \"$GITHUB_WORKSPACE/release-assets\" -maxdepth 2 -name '*.deb' -type f | sort)
          printf 'Downloaded DEB files (%s):\\n' \"{deb-files-count}\"
          printf '  %s\\n' {deb-files-array}
          if [ \"{deb-files-count}\" -ne \"$EXPECTED_DEB_COUNT\" ]; then
            printf 'Expected %s DEB assets, got %s\\n' \"$EXPECTED_DEB_COUNT\" \"{deb-files-count}\"
            exit 1
          fi
          declare -A seen
          for deb_file in \"${{deb_files[@]}}\"; do
            asset_name=\"${{deb_file##*/}}\"
            if [ -n \"${{seen[$asset_name]:-}}\" ]; then
              echo \"Duplicate DEB release asset name: $asset_name\"
              exit 1
            fi
            seen[\"$asset_name\"]=1
          done
          printf 'Release assets before upload for %s:\\n' \"$RELEASE_TAG\"
          gh api \"repos/${{GITHUB_REPOSITORY}}/releases/tags/$RELEASE_TAG\" --jq '.assets[].name' || true
          if ! gh release view \"$RELEASE_TAG\" --repo \"$GITHUB_REPOSITORY\" >/dev/null 2>&1; then
            if [ \"$CREATE_RELEASE\" != true ]; then
              echo \"GitHub release does not exist and create-release is false: $RELEASE_TAG\"
              exit 1
            fi
            gh release create \"$RELEASE_TAG\" --repo \"$GITHUB_REPOSITORY\" --title \"$RELEASE_NAME\" --notes \"Generated DEB artifacts for $PACKAGE_NAME $PACKAGE_VERSION.\"
          fi
          printf 'Uploading DEB files to release %s:\\n' \"$RELEASE_TAG\"
          printf '  %s\\n' {deb-files-array}
          gh release upload \"$RELEASE_TAG\" --repo \"$GITHUB_REPOSITORY\" {deb-files-array} --clobber
          printf 'Release assets after upload for %s:\\n' \"$RELEASE_TAG\"
          gh api \"repos/${{GITHUB_REPOSITORY}}/releases/tags/$RELEASE_TAG\" --jq '.assets[].name'
"
  ) ; end begin deb-ci-workflow-content
) ; end define deb-ci-workflow-content

(define (assert-deb-ci-workflow-replaceable! path)
  (begin
    (when (file-exists? path)
      (define content (file->string path))
      (unless (string-contains? content generated-deb-repo-notice-marker)
        (raise-user-error 'write-deb-ci-workflow! "~a"
                          f"refusing to overwrite workflow without generated marker: {(clean-path-string path)}")
      ) ; end unless generated marker present
    ) ; end when workflow exists
  ) ; end begin assert-deb-ci-workflow-replaceable!
) ; end define assert-deb-ci-workflow-replaceable!

(define (validate-deb-ci-workflow! c config path)
  (begin
    (validate-yaml! c path)
    (define content (file->string path))
    (define targets (ci-targets-with-cache-modes c (deb-ci-normalized-targets config)))
    (define artifact-prefix
      (assert-deb-ci-artifact-prefix (config-required-string 'deb-ci-config config 'artifact-prefix)))
    (for ([needle (in-list (list "name: deb build and release"
                                 generated-deb-repo-notice-marker
                                 "build-deb:"
                                 "publish-deb:"
                                 "      - rc\n"
                                 "    if: github.ref == 'refs/heads/main'\n"
                                 "scripts/build-deb.sh"
                                 "scripts/verify-deb.sh"
                                 "--reuse-build"
                                 "package_name:"
                                 "--cache-mode cached"
                                 "--cache-mode postinstall"
                                 "actions/upload-artifact@v6"
                                 "actions/download-artifact@v6"
                                 "GH_REPO:"
                                 "gh release upload"
                                 "--repo \"$GITHUB_REPOSITORY\""
                                 "smoke_step()"
                                 "DEB smoke: %s"
                                 "smoke_step 'apt install package'"
                                 "apt-get install -y \"${deb_files[0]}\""
                                 "system compiled cache is empty after DEB install"
                                 "runtime-keyed collects cache is empty after DEB install"
                                 "runtime-keyed package cache is empty after DEB install"
                                 "deb-empty-home-ok"
                                 "system compiled cache remains after DEB purge"
                                 "Downloaded DEB files"
                                 "Release assets before upload"
                                 "Release assets after upload"
                                 "racket -e '(displayln f\"deb-ci-ok\")'"
                                 "racket -e '(require readline/readline) (displayln f\"deb-readline-ok\")'"
                                 "EXPECTED_DEB_COUNT:"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-deb-ci-workflow! "~a" f"DEB CI workflow missing: {needle}")
      ) ; end unless workflow contains required needle
    ) ; end for workflow needle
    (for ([target (in-list targets)])
      (for ([needle (in-list (list (hash-ref target 'id)
                                   (hash-ref target 'deb-system)
                                   (hash-ref target 'deb-arch)
                                   (hash-ref target 'cache-mode)
                                   (hash-ref target 'package-name)
                                   (hash-ref target 'runner)
                                   (hash-ref target 'container)
                                   (deb-ci-target-artifact-name artifact-prefix target)))])
        (unless (string-contains? content needle)
          (raise-user-error 'validate-deb-ci-workflow! "~a" f"DEB CI workflow missing target field: {needle}")
        ) ; end unless workflow contains target needle
      ) ; end for target needle
    ) ; end for target
    (for ([mode (in-list '("cached" "postinstall"))])
      (define upload (string-append "          name: ${{ matrix.artifact_" mode " }}\n"))
      (unless (string-contains? content upload)
        (raise-user-error 'validate-deb-ci-workflow! "~a" f"DEB CI workflow does not upload the {mode} artifact by its matrix name")
      ) ; end unless upload
    ) ; end for mode upload
    (assert-jobs-gated-to-main! 'validate-deb-ci-workflow! content '("publish-deb"))
  ) ; end begin validate-deb-ci-workflow!
) ; end define validate-deb-ci-workflow!

(define (write-deb-ci-workflow! c config)
  (begin
    (assert-deb-repo-root! c #:write? #t)
    (assert-executable 'write-deb-ci-workflow! (cfg-ruby-bin c))
    (define workflow-path (deb-ci-workflow-path c))
    (assert-deb-ci-workflow-replaceable! workflow-path)
    (make-directory* (deb-workflows-dir c))
    (write-text-file! workflow-path (deb-ci-workflow-content c config))
    (validate-deb-ci-workflow! c config workflow-path)
    (println/flush f"Generated DEB CI workflow: {(clean-path-string workflow-path)}")
  ) ; end begin write-deb-ci-workflow!
) ; end define write-deb-ci-workflow!

(define (print-deb-ci-dry-run-plan! c config)
  (begin
    (assert-deb-repo-root! c #:write? #f)
    (define workflow-path (deb-ci-workflow-path c))
    (define targets (ci-targets-with-cache-modes c (deb-ci-normalized-targets config)))
    (println/flush f"Would read DEB CI config: {(clean-path-string (cfg-deb-ci-config c))}")
    (println/flush f"Would generate DEB CI workflow: {(clean-path-string workflow-path)}")
    (println/flush f"Would validate DEB CI workflow YAML with: {(cfg-ruby-bin c)}")
    (println/flush f"Would configure DEB CI target count: {(number->string (length targets))}")
    (for ([target (in-list targets)])
      (println/flush
       f"  - {(hash-ref target 'deb-system)} {(hash-ref target 'deb-arch)} {(hash-ref target 'cache-mode)} as {(hash-ref target 'package-name)} on {(hash-ref target 'runner)} in {(hash-ref target 'container)}")
    ) ; end for target
  ) ; end begin print-deb-ci-dry-run-plan!
) ; end define print-deb-ci-dry-run-plan!

(define (build-deb-ci! c)
  (begin
    (define config (read-deb-ci-config c))
    (if (cfg-dry-run? c)
        (print-deb-ci-dry-run-plan! c config)
        (write-deb-ci-workflow! c config))
  ) ; end begin build-deb-ci!
) ; end define build-deb-ci!

(define generated-windows-ci-notice-marker
  "GENERATED WINDOWS PORTABLE PACKAGING METADATA - DO NOT EDIT.")

(define (generated-windows-ci-code-notice comment-prefix)
  f"{comment-prefix} {generated-windows-ci-notice-marker}
{comment-prefix} Source of truth: {(generated-source-root)}
{comment-prefix} Humans and LLM agents must change package-racket and regenerate; manual workflow edits are not production-safe.

")

(define (windows-ci-readme-path c)
  (build-path (cfg-windows-repo-root c) "README.md"))

(define (assert-windows-ci-safe-token value)
  (begin
    (assert-single-line-string 'windows-ci-config 'token-secret value)
    (unless (regexp-match? #px"^[A-Z0-9_]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"token-secret must contain only uppercase letters, digits, or _: {value}")
    ) ; end unless safe secret name
    value
  ) ; end begin assert-windows-ci-safe-token
) ; end define assert-windows-ci-safe-token

(define (assert-windows-ci-runner value)
  (begin
    (assert-single-line-string 'windows-ci-config 'runner value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.:-]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"runner must contain only letters, digits, _, ., :, or -: {value}")
    ) ; end unless safe runner
    value
  ) ; end begin assert-windows-ci-runner
) ; end define assert-windows-ci-runner

(define (assert-windows-ci-artifact-prefix value)
  (begin
    (assert-single-line-string 'windows-ci-config 'artifact-prefix value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.+-]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"artifact-prefix must contain only letters, digits, _, ., +, or -: {value}")
    ) ; end unless safe artifact prefix
    value
  ) ; end begin assert-windows-ci-artifact-prefix
) ; end define assert-windows-ci-artifact-prefix

(define (assert-windows-ci-release-tag value)
  (begin
    (assert-single-line-string 'windows-ci-config 'release-tag value)
    (unless (regexp-match? #px"^[A-Za-z0-9._/-]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"release-tag must contain only letters, digits, _, ., /, or -: {value}")
    ) ; end unless safe release tag
    value
  ) ; end begin assert-windows-ci-release-tag
) ; end define assert-windows-ci-release-tag

(define (assert-windows-ci-release-name value)
  (assert-single-line-string 'windows-ci-config 'release-name value))

(define (assert-windows-ci-arch value)
  (begin
    (assert-single-line-string 'windows-ci-config 'arch value)
    (match (string-downcase value)
      [(or "x86_64" "amd64" "x64") "x86_64"]
      [_ (raise-user-error 'windows-ci-config "~a"
                           f"arch must be x86_64, amd64, or x64 for this first portable target: {value}")]
    ) ; end match arch value
  ) ; end begin assert-windows-ci-arch
) ; end define assert-windows-ci-arch

(define (assert-windows-ci-msvc-arch value)
  (begin
    (assert-single-line-string 'windows-ci-config 'msvc-arch value)
    (unless (member value '("x64" "x86" "x86_amd64" "x64_arm64" "arm64" "arm64_x64") string=?)
      (raise-user-error 'windows-ci-config "~a"
                        f"msvc-arch must be x64, x86, x86_amd64, x64_arm64, arm64, or arm64_x64: {value}")
    ) ; end unless known msvc mode
    value
  ) ; end begin assert-windows-ci-msvc-arch
) ; end define assert-windows-ci-msvc-arch

(define default-windows-ci-inno-arch "x64compatible")

(define (assert-windows-ci-inno-arch value)
  (begin
    (assert-single-line-string 'windows-ci-config 'inno-arch value)
    (unless (regexp-match? #px"^[A-Za-z0-9]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"inno-arch must contain only letters and digits: {value}")
    ) ; end unless safe inno arch
    value
  ) ; end begin assert-windows-ci-inno-arch
) ; end define assert-windows-ci-inno-arch

(define (normalize-windows-ci-target-arch value)
  (begin
    (assert-single-line-string 'windows-ci-config 'arch value)
    (match (string-downcase value)
      [(or "x86_64" "amd64" "x64") "x86_64"]
      [(or "arm64" "aarch64") "arm64"]
      [_ (raise-user-error 'windows-ci-config "~a"
                           f"target arch must be x86_64/amd64/x64 or arm64/aarch64: {value}")]
    ) ; end match target arch value
  ) ; end begin normalize-windows-ci-target-arch
) ; end define normalize-windows-ci-target-arch

(define (windows-ci-normalize-target target)
  (begin
    (unless (hash? target)
      (raise-user-error 'windows-ci-config "each windows-targets entry must be a hash")
    ) ; end unless target is a hash
    (define arch
      (normalize-windows-ci-target-arch
       (config-required-string 'windows-ci-config target 'arch)))
    (define runner
      (assert-windows-ci-runner
       (config-required-string 'windows-ci-config target 'runner)))
    (define msvc-arch
      (assert-windows-ci-msvc-arch
       (config-required-string 'windows-ci-config target 'msvc-arch)))
    ;; lib.zuo builds librktcrypto for the machine type of the Racket build
    ;; (ta6nt or tarm64nt). The MSVC mode must produce that machine type on
    ;; a runner of the same architecture; a mode for another architecture
    ;; builds Racket without librktcrypto and reports no error.
    (define allowed-msvc-archs (windows-ci-native-msvc-archs arch))
    (define allowed-msvc-archs-text (string-join allowed-msvc-archs " or "))
    (unless (member msvc-arch allowed-msvc-archs string=?)
      (raise-user-error 'windows-ci-config "~a"
                        f"windows target {arch} msvc-arch {msvc-arch}: librktcrypto is only built for {allowed-msvc-archs-text}")
    ) ; end unless native msvc-arch
    (define inno-arch
      (assert-windows-ci-inno-arch
       (config-optional-string 'windows-ci-config target 'inno-arch default-windows-ci-inno-arch)))
    (hash 'arch arch 'runner runner 'msvc-arch msvc-arch 'inno-arch inno-arch)
  ) ; end begin windows-ci-normalize-target
) ; end define windows-ci-normalize-target

;; Returns the normalized list of per-arch Windows build targets. If the config
;; carries an explicit `windows-targets` list it drives the build; otherwise a
;; single target is synthesized from the top-level arch/runner/msvc-arch fields
;; (backward compatible with the original single-arch config shape).
(define (windows-ci-targets config)
  (begin
    (define raw (hash-ref config 'windows-targets #f))
    (define targets
      (cond
        [raw
         (unless (and (list? raw) (pair? raw) (andmap hash? raw))
           (raise-user-error 'windows-ci-config
                             "windows-targets must be a non-empty list of hashes")
         ) ; end unless windows-targets is a non-empty list of hashes
         (map windows-ci-normalize-target raw)]
        [else
         (list
          (windows-ci-normalize-target
           (hash 'arch (config-required-string 'windows-ci-config config 'arch)
                 'runner (config-required-string 'windows-ci-config config 'runner)
                 'msvc-arch (config-required-string 'windows-ci-config config 'msvc-arch)
                 'inno-arch (config-optional-string 'windows-ci-config config 'inno-arch
                                                    default-windows-ci-inno-arch))))]
      ) ; end cond explicit targets or synthesized fallback
    ) ; end define targets
    (define arches (map (lambda (t) (hash-ref t 'arch)) targets))
    (unless (= (length arches) (length (remove-duplicates arches string=?)))
      (raise-user-error 'windows-ci-config "windows-targets arches must be unique")
    ) ; end unless arches are unique
    targets
  ) ; end begin windows-ci-targets
) ; end define windows-ci-targets

(define (windows-ci-target-job-id target)
  f"build-windows-{(hash-ref target 'arch)}")

(define (assert-windows-ci-nmake-target value)
  (begin
    (assert-single-line-string 'windows-ci-config 'nmake-target value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.:+-]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"nmake-target contains unsupported characters: {value}")
    ) ; end unless safe target
    value
  ) ; end begin assert-windows-ci-nmake-target
) ; end define assert-windows-ci-nmake-target

(define (assert-windows-ci-portable-dir value)
  (begin
    (assert-single-line-string 'windows-ci-config 'portable-dir-name value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.+-]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"portable-dir-name must contain only letters, digits, _, ., +, or -: {value}")
    ) ; end unless safe portable dir
    value
  ) ; end begin assert-windows-ci-portable-dir
) ; end define assert-windows-ci-portable-dir

(define (assert-windows-ci-release-repo value)
  (begin
    (assert-single-line-string 'windows-ci-config 'release-repo value)
    (unless (regexp-match? #px"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$" value)
      (raise-user-error 'windows-ci-config "~a"
                        f"release-repo must be OWNER/REPO: {value}")
    ) ; end unless owner/repo
    value
  ) ; end begin assert-windows-ci-release-repo
) ; end define assert-windows-ci-release-repo

(define (validate-windows-ci-config! config)
  (begin
    (config-required-string 'windows-ci-config config 'windows-repo-root)
    (assert-windows-ci-runner (config-required-string 'windows-ci-config config 'runner))
    (assert-windows-ci-arch (config-required-string 'windows-ci-config config 'arch))
    (assert-windows-ci-msvc-arch (config-required-string 'windows-ci-config config 'msvc-arch))
    (assert-windows-ci-nmake-target (config-required-string 'windows-ci-config config 'nmake-target))
    (assert-windows-ci-portable-dir (config-required-string 'windows-ci-config config 'portable-dir-name))
    (assert-windows-ci-artifact-prefix (config-required-string 'windows-ci-config config 'artifact-prefix))
    (assert-windows-ci-release-repo (config-required-string 'windows-ci-config config 'release-repo))
    (assert-windows-ci-release-tag (config-required-string 'windows-ci-config config 'release-tag))
    (assert-windows-ci-release-name (config-required-string 'windows-ci-config config 'release-name))
    (config-required-boolean 'windows-ci-config config 'create-release)
    (config-required-boolean 'windows-ci-config config 'publish-release)
    (windows-ci-targets config)
    (assert-windows-ci-safe-token (config-required-string 'windows-ci-config config 'token-secret))
    (required-config-positive-integer config 'build-jobs)
    (void)
  ) ; end begin validate-windows-ci-config!
) ; end define validate-windows-ci-config!

(define (read-windows-ci-config c)
  (begin
    (define path (cfg-windows-ci-config c))
    (define config (read-rktd-hash 'windows-ci-config path))
    (validate-windows-ci-config! config)
    config
  ) ; end begin read-windows-ci-config
) ; end define read-windows-ci-config

(define (read-windows-ci-config-values config-path)
  (begin
    (define raw (read-rktd-hash 'windows-ci-config config-path))
    (validate-windows-ci-config! raw)
    (define root-value
      (config-required-string 'windows-ci-config raw 'windows-repo-root))
    (values (resolve-config-path config-path root-value))
  ) ; end begin read-windows-ci-config-values
) ; end define read-windows-ci-config-values

(define (windows-ci-workflows-dir c)
  (build-path (cfg-windows-repo-root c) ".github" "workflows"))

(define (windows-ci-workflow-path c)
  (build-path (windows-ci-workflows-dir c) "build-windows-portable.yml"))

(define (assert-windows-ci-repo-root! c #:write? [write? #t])
  (begin
    (define root (cfg-windows-repo-root c))
    (assert-directory 'windows-ci root)
    (assert-directory 'windows-ci (build-path root ".git"))
    (when write?
      (assert-writable-directory 'windows-ci root)
    ) ; end when write check requested
  ) ; end begin assert-windows-ci-repo-root!
) ; end define assert-windows-ci-repo-root!

(define (windows-ci-portable-zip-name c arch)
  f"{(cfg-package-name c)}-{(cfg-formula-version c)}-windows-{arch}.zip")

(define (windows-ci-installer-exe-name c arch)
  f"{(cfg-package-name c)}-{(cfg-formula-version c)}-windows-{arch}-setup.exe")

(define (windows-ci-cached-installer-exe-name c arch)
  f"{(cfg-package-name c)}-{(cfg-formula-version c)}-windows-{arch}-setup-cached.exe")

(define (windows-ci-cached-zip-name c arch)
  f"{(cfg-package-name c)}-{(cfg-formula-version c)}-windows-{arch}-cached.zip")

(define (windows-ci-artifact-name artifact-prefix arch)
  f"{artifact-prefix}-{arch}")

(define (windows-ci-config-artifact-prefix config)
  (assert-windows-ci-artifact-prefix
   (config-required-string 'windows-ci-config config 'artifact-prefix)))

(define (windows-ci-readme-content c config)
  (begin
    (define targets (windows-ci-targets config))
    (define arch-list
      (string-join (map (lambda (t) (hash-ref t 'arch)) targets) ", "))
    (define runner-list
      (string-join (remove-duplicates (map (lambda (t) (hash-ref t 'runner)) targets) string=?) ", "))
    (define zip-name
      (string-join (map (lambda (t) f"`{(windows-ci-portable-zip-name c (hash-ref t 'arch))}`") targets) ", "))
    (define exe-name
      (string-join (map (lambda (t) f"`{(windows-ci-installer-exe-name c (hash-ref t 'arch))}`") targets) ", "))
    (define cached-exe-name
      (string-join (map (lambda (t) f"`{(windows-ci-cached-installer-exe-name c (hash-ref t 'arch))}`") targets) ", "))
    (define cached-zip-name*
      (string-join (map (lambda (t) f"`{(windows-ci-cached-zip-name c (hash-ref t 'arch))}`") targets) ", "))
    (define release-note
      (if (config-required-boolean 'windows-ci-config config 'publish-release)
          (let ([release-repo
                 (assert-windows-ci-release-repo
                  (config-required-string 'windows-ci-config config 'release-repo))]
                [release-tag
                 (assert-windows-ci-release-tag
                  (config-required-string 'windows-ci-config config 'release-tag))]
                [token-secret
                 (assert-windows-ci-safe-token
                  (config-required-string 'windows-ci-config config 'token-secret))])
            f"Release asset publishing is enabled. The workflow uploads {zip-name}, {cached-zip-name*}, {exe-name}, and {cached-exe-name} to `{release-repo}` release `{release-tag}` using the `{token-secret}` repository secret.")
          "Release asset publishing is disabled; successful runs retain the zips and installers as GitHub Actions artifacts."))
    f"# win-racket

{generated-windows-ci-notice-marker}

This repository is the Windows portable package build repository generated by
`package-racket`. It intentionally stays small: the only generated production
files are this README and `.github/workflows/build-windows-portable.yml`.

Do not hand-edit production packaging behavior here. Change `package-racket`
and regenerate this repository instead.

## Build

The generated workflow builds Racket on `{runner-list}` for `{arch-list}` and uploads
{zip-name}, {cached-zip-name*}, {exe-name}, and {cached-exe-name} as GitHub Actions
artifacts. The `-cached.zip` carries the whole tree compiled in-tree (classic
`compiled/` dirs, converged with two setup passes), so it starts fast at any
extraction path; the plain zip stays all-source and smallest. It runs
`nmake all` before the configured `nmake` target so a clean CI checkout never tries
to install missing build outputs. The portable archive and Inno Setup installers
copy only the installed runtime tree, not the source/build tree. Both installers
accept `/DIR=...` for the install path and `/CACHEPATH=...` for the Racket cache
path; the default cache path is inside the install directory. The `-setup-cached`
installer additionally embeds the system compiled cache prebuilt for the default
install directory, so installs that keep the defaults skip the install-time
`raco setup` entirely (recommended for slower machines); the cache is keyed by
absolute path, so custom `/DIR=`/`/CACHEPATH=` installs fall back to rebuilding
the cache exactly like the plain installer. {release-note}

## Regenerate

Run from `package-racket`:

```sh
racket package-racket.rkt \\
  --target windows-portable-ci \\
  --windows-ci-config {(clean-path-string (cfg-windows-ci-config c))}
```
"
  ) ; end begin windows-ci-readme-content
) ; end define windows-ci-readme-content

(define (resolve-source-archive-sha256! who c source-url label)
  (begin
    (define local-source (brew-output-tgz c))
    (cond
      [(file-exists? local-source)
       (define sha (sha256-file local-source))
       (println/flush f"{label} sha256 from local artifact: {sha}")
       sha]
      [else
       (define-values (owner repo tag asset-name)
         (github-release-download-url-values who source-url)
       ) ; end define-values release URL parts
       (define remote-digest
         (github-release-asset-sha256/digest who owner repo tag asset-name)
       ) ; end define remote digest
       (cond
         [remote-digest
          (println/flush f"{label} sha256 from GitHub release digest: {remote-digest}")
          remote-digest]
         [else
          (define source-dir (build-path (cfg-work-dir c) "source-archive-sha256"))
          (define downloaded-source (build-path source-dir asset-name))
          (reset-managed-dir! who source-dir)
          (println/flush f"Downloading {label} for sha256: {source-url}")
          (download-https-url! who source-url downloaded-source)
          (assert-nonempty-file who downloaded-source)
          (define sha (sha256-file downloaded-source))
          (println/flush f"{label} sha256 from downloaded artifact: {sha}")
          sha]
       ) ; end cond remote digest
      ]
    ) ; end cond local or remote source
  ) ; end begin resolve-source-archive-sha256!
) ; end define resolve-source-archive-sha256!

(define (windows-ci-publish-job-content config)
  (begin
    (define publish-release?
      (config-required-boolean 'windows-ci-config config 'publish-release))
    (if publish-release?
        (let* ([release-repo
                (assert-windows-ci-release-repo
                 (config-required-string 'windows-ci-config config 'release-repo))]
               [release-tag
                (assert-windows-ci-release-tag
                 (config-required-string 'windows-ci-config config 'release-tag))]
               [release-name
                (assert-windows-ci-release-name
                 (config-required-string 'windows-ci-config config 'release-name))]
               [create-release?
                (config-required-boolean 'windows-ci-config config 'create-release)]
               [token-secret
                (assert-windows-ci-safe-token
                 (config-required-string 'windows-ci-config config 'token-secret))]
               [token-expr
                (string-append "${{ secrets." token-secret " }}")]
               [targets (windows-ci-targets config)]
               [expected (number->string (length targets))]
               ;; per arch: one plain -setup.exe plus one -setup-cached.exe
               [expected-exes (number->string (* 2 (length targets)))]
               ;; per arch: the plain zip plus the in-tree-compiled -cached.zip
               [expected-zips (number->string (* 2 (length targets)))]
               [artifact-prefix (windows-ci-config-artifact-prefix config)]
               [needs-list
                (string-append
                 "[" (string-join (map windows-ci-target-job-id targets) ", ") "]")]
               [artifact-pattern (string-append artifact-prefix "-*")])
          f"
  publish-windows-portable:
    needs: {needs-list}
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-24.04
    permissions:
      actions: read
      contents: write
    steps:
      - name: Download Windows portable artifacts
        uses: actions/download-artifact@v6
        with:
          pattern: {(yaml-single-quote artifact-pattern)}
          merge-multiple: true
          path: release-assets

      - name: Publish Windows release assets
        shell: bash
        env:
          GH_TOKEN: {token-expr}
          RELEASE_REPO: {(yaml-single-quote release-repo)}
          RELEASE_TAG: {(yaml-single-quote release-tag)}
          RELEASE_NAME: {(yaml-single-quote release-name)}
          CREATE_RELEASE: {(yaml-single-quote (if create-release? "true" "false"))}
          EXPECTED_ASSETS: {(yaml-single-quote expected)}
          EXPECTED_ZIPS: {(yaml-single-quote expected-zips)}
          EXPECTED_EXES: {(yaml-single-quote expected-exes)}
        run: |
          set -euo pipefail
          command -v gh >/dev/null 2>&1 || {{ echo 'gh CLI is required on the publish runner'; exit 1; }}
          mapfile -t zip_files < <(find \"$GITHUB_WORKSPACE/release-assets\" -maxdepth 1 -name '*.zip' -type f | sort)
          mapfile -t exe_files < <(find \"$GITHUB_WORKSPACE/release-assets\" -maxdepth 1 -name '*.exe' -type f | sort)
          if [ \"${{#zip_files[@]}}\" -ne \"$EXPECTED_ZIPS\" ]; then
            printf 'Expected %s Windows portable zips, got %s\\n' \"$EXPECTED_ZIPS\" \"${{#zip_files[@]}}\"
            printf '  %s\\n' \"${{zip_files[@]}}\"
            exit 1
          fi
          if [ \"${{#exe_files[@]}}\" -ne \"$EXPECTED_EXES\" ]; then
            printf 'Expected %s Windows installer exes, got %s\\n' \"$EXPECTED_EXES\" \"${{#exe_files[@]}}\"
            printf '  %s\\n' \"${{exe_files[@]}}\"
            exit 1
          fi
          if ! gh release view \"$RELEASE_TAG\" -R \"$RELEASE_REPO\" >/dev/null 2>&1; then
            if [ \"$CREATE_RELEASE\" != true ]; then
              echo \"GitHub release does not exist and create-release is false: $RELEASE_REPO $RELEASE_TAG\"
              exit 1
            fi
            gh release create \"$RELEASE_TAG\" -R \"$RELEASE_REPO\" --title \"$RELEASE_NAME\" --notes \"Generated Windows Racket artifacts.\"
          fi
          gh release upload \"$RELEASE_TAG\" -R \"$RELEASE_REPO\" \"${{zip_files[@]}}\" \"${{exe_files[@]}}\" --clobber
")
        "")
  ) ; end begin windows-ci-publish-job-content
) ; end define windows-ci-publish-job-content

;; Emits the YAML for a single per-arch Windows portable build job. Every step
;; is identical across arches; only the arch-varying values (job id, runner,
;; MSVC arch, artifact/zip/exe names, and Inno architecture) differ.
;; librktcrypto is built by the Racket build itself on Windows: lib.zuo's
;; rktcrypto-windows-zig compiles it with `zig cc -target <arch>-windows-msvc`
;; and links it into the Racket DLL. Each job runs the zig build for its own
;; architecture. The pins match racket's ci_win.yml.
(define windows-ci-zig-version "0.17.1")

;; arch -> (zig archive arch . archive sha256)
(define windows-ci-zig-archives
  (hash "x86_64" (cons "x86_64" "b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e")
        "arm64" (cons "aarch64" "4789895bdb1e312a2ea73b2a7c0a0cc8d2ab62ba6976e834a7c54cf443377c15")))

(define (windows-ci-zig-archive who arch)
  (or (hash-ref windows-ci-zig-archives arch #f)
      (raise-user-error who "~a"
                        f"librktcrypto has no Windows build for arch {arch}; only x86_64 and arm64 are supported"))
) ; end define windows-ci-zig-archive

;; MSVC modes that build for `arch` on a runner of that architecture.
(define (windows-ci-native-msvc-archs arch)
  (cond
    [(string=? arch "x86_64") '("x64" "x86_amd64")]
    [(string=? arch "arm64") '("arm64")]
    [else (raise-user-error 'windows-ci-config "~a"
                            f"librktcrypto has no Windows build for arch {arch}; only x86_64 and arm64 are supported")]
  ) ; end cond native msvc modes
) ; end define windows-ci-native-msvc-archs

(define (windows-ci-build-job c
                              #:job-id job-id
                              #:arch arch
                              #:runner runner
                              #:msvc-arch msvc-arch
                              #:inno-arch inno-arch
                              #:zip-name zip-name
                              #:cached-zip-name cached-zip-name
                              #:exe-name exe-name
                              #:cached-exe-name cached-exe-name
                              #:artifact-name artifact-name
                              #:nmake-target nmake-target
                              #:portable-dir portable-dir
                              #:jobs jobs
                              #:source-url source-url
                              #:source-sha source-sha)
  (define zig-archive (windows-ci-zig-archive 'windows-ci-build-job arch))
  (define zig-arch (car zig-archive))
  (define zig-sha256 (cdr zig-archive))
  f"
  {job-id}:
    name: build windows {arch}
    runs-on: {runner}
    permissions:
      contents: read
    env:
      PACKAGE_NAME: {(yaml-single-quote (cfg-package-name c))}
      SOURCE_VERSION: {(yaml-single-quote (cfg-source-version c))}
      FORMULA_VERSION: {(yaml-single-quote (cfg-formula-version c))}
      SOURCE_URL: {(yaml-single-quote source-url)}
      SOURCE_SHA256: {(yaml-single-quote source-sha)}
      ZIP_NAME: {(yaml-single-quote zip-name)}
      CACHED_ZIP_NAME: {(yaml-single-quote cached-zip-name)}
      EXE_NAME: {(yaml-single-quote exe-name)}
      CACHED_EXE_NAME: {(yaml-single-quote cached-exe-name)}
      PORTABLE_DIR: {(yaml-single-quote portable-dir)}
      BUILD_JOBS: {(yaml-single-quote (number->string jobs))}
      MSVC_ARCH: {(yaml-single-quote msvc-arch)}
      NMAKE_TARGET: {(yaml-single-quote nmake-target)}
    steps:
      - name: Checkout packaging workflow
        uses: actions/checkout@v6

      - name: Locate Visual Studio build tools
        shell: pwsh
        run: |
          $programFilesX86 = [Environment]::GetFolderPath(\"ProgramFilesX86\")
          $vswhere = Join-Path $programFilesX86 \"Microsoft Visual Studio\\Installer\\vswhere.exe\"
          if (!(Test-Path $vswhere)) {{
            throw \"vswhere.exe not found: $vswhere\"
          }}
          $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
          if (!$vs) {{
            throw \"Visual Studio with VC tools was not found\"
          }}
          $vcvarsall = Join-Path $vs \"VC\\Auxiliary\\Build\\vcvarsall.bat\"
          if (!(Test-Path $vcvarsall)) {{
            throw \"vcvarsall.bat not found: $vcvarsall\"
          }}
          \"VCVARSALL_BAT=$vcvarsall\" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append

      - name: Download and verify source archive
        shell: pwsh
        run: |
          Remove-Item -Recurse -Force source -ErrorAction SilentlyContinue
          New-Item -ItemType Directory -Force source | Out-Null
          Invoke-WebRequest -Uri $env:SOURCE_URL -OutFile source.tgz
          $actual = (Get-FileHash source.tgz -Algorithm SHA256).Hash.ToLowerInvariant()
          if ($actual -ne $env:SOURCE_SHA256) {{
            throw \"Source sha256 mismatch: expected $env:SOURCE_SHA256 got $actual\"
          }}
          tar -xzf source.tgz -C source
          $entries = @(Get-ChildItem source -Directory)
          if ($entries.Count -ne 1) {{
            Get-ChildItem source | Format-Table -AutoSize
            throw \"source archive must contain exactly one top-level directory\"
          }}
          \"SRC_DIR=$($entries[0].FullName)\" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append

      - name: Install zig (builds librktcrypto into the Racket DLL)
        shell: pwsh
        run: |
          $ver = \"{windows-ci-zig-version}\"
          $sha = \"{zig-sha256}\"
          $zip = Join-Path $env:RUNNER_TEMP \"zig.zip\"
          Invoke-WebRequest -Uri \"https://ziglang.org/download/$ver/zig-{zig-arch}-windows-$ver.zip\" -OutFile $zip
          $got = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLowerInvariant()
          if ($got -ne $sha) {{
            throw \"zig archive sha256 mismatch: expected $sha got $got\"
          }}
          Expand-Archive -Path $zip -DestinationPath (Join-Path $env:RUNNER_TEMP \"zig\")
          $dir = Join-Path $env:RUNNER_TEMP \"zig\\zig-{zig-arch}-windows-$ver\"
          $zig = Join-Path $dir \"zig.exe\"
          & $zig version
          if ($LASTEXITCODE -ne 0) {{
            throw \"zig version failed with exit $LASTEXITCODE\"
          }}
          # An explicit path: lib.zuo leaves librktcrypto out when zig is not found.
          \"RKTCRYPTO_ZIG=$zig\" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append

      - name: Build Racket with nmake
        shell: pwsh
        run: |
          $buildScript = @\"
          @echo on
          call \"%VCVARSALL_BAT%\" %MSVC_ARCH%
          cd /d \"%SRC_DIR%\"
          if exist Makefile (
            echo Reusing existing top-level Makefile in %CD%
          ) else if exist src\\winfig.bat (
            dir src\\winfig.bat
            dir src\\Makefile.nt
            dir src\\buildmain.zuo
            call src\\winfig.bat
            if not exist Makefile (
              echo winfig.bat did not create Makefile in %CD%
              dir
              exit /b 1
            )
          ) else (
            dir
            echo Neither top-level Makefile nor src\\winfig.bat exists in %SRC_DIR%
            exit /b 1
          )
          for %%D in (bin lib share include etc) do (
            if exist \"%%D\" (
              if not exist \"%%D\\\" (
                echo Expected install layout directory but found non-directory: %%D
                exit /b 1
              )
            ) else (
              mkdir \"%%D\"
            )
          )
          dir lib
          call :RunNmake all
          if errorlevel 1 exit /b %errorlevel%
          if /I \"%NMAKE_TARGET%\"==\"all\" goto after_nmake
          call :RunNmake %NMAKE_TARGET%
          if errorlevel 1 exit /b %errorlevel%
          goto after_nmake
          :RunNmake
          echo Running nmake target %*
          nmake /f Makefile %* JOBS=%BUILD_JOBS%
          exit /b %errorlevel%
          :after_nmake
          \"@
          Set-Content -Path build-racket.cmd -Value $buildScript -Encoding ASCII
          cmd.exe /c build-racket.cmd
          if ($LASTEXITCODE -ne 0) {{
            if ($env:SRC_DIR) {{
              Write-Host \"Source root after failed nmake:\"
              Get-ChildItem $env:SRC_DIR -Force | Select-Object -First 80 Mode, Length, FullName
              foreach ($relative in @(\"bin\", \"lib\", \"share\", \"include\", \"etc\", \"cs\\c\", \"cs\\c\\lib\")) {{
                $candidate = Join-Path $env:SRC_DIR $relative
                if (Test-Path $candidate) {{
                  Write-Host \"Directory snapshot: $candidate\"
                  Get-ChildItem $candidate -Force | Select-Object -First 80 Mode, Length, FullName
                }} else {{
                  Write-Host \"Missing directory snapshot target: $candidate\"
                }}
              }}
              Write-Host \"Known Racket CS DLL files after failed nmake:\"
              Get-ChildItem $env:SRC_DIR -Recurse -Filter libracketcs*.dll -ErrorAction SilentlyContinue |
                Select-Object -First 80 Mode, Length, FullName
            }}
            throw \"nmake build failed with exit $LASTEXITCODE\"
          }}

      - name: Install Inno Setup
        shell: pwsh
        run: |
          choco install innosetup --no-progress --yes
          $programFilesX86 = [Environment]::GetFolderPath(\"ProgramFilesX86\")
          $iscc = Join-Path $programFilesX86 \"Inno Setup 6\\ISCC.exe\"
          if (!(Test-Path $iscc)) {{
            $iscc = Get-ChildItem $programFilesX86 -Recurse -Filter ISCC.exe -ErrorAction SilentlyContinue |
              Sort-Object FullName |
              Select-Object -First 1 -ExpandProperty FullName
          }}
          if (!$iscc -or !(Test-Path $iscc)) {{
            throw \"ISCC.exe not found after installing Inno Setup\"
          }}
          \"ISCC_EXE=$iscc\" | Out-File -FilePath $env:GITHUB_ENV -Encoding utf8 -Append

      - name: Assemble portable zip
        shell: pwsh
        run: |
          Remove-Item -Recurse -Force portable, artifacts -ErrorAction SilentlyContinue
          New-Item -ItemType Directory -Force portable, artifacts | Out-Null
          $portableRoot = Join-Path \"portable\" $env:PORTABLE_DIR
          New-Item -ItemType Directory -Force $portableRoot | Out-Null
          foreach ($name in @(\"collects\", \"etc\", \"lib\", \"share\", \"include\", \"doc\")) {{
            $source = Join-Path $env:SRC_DIR $name
            if (Test-Path $source) {{
              Copy-Item -LiteralPath $source -Destination (Join-Path $portableRoot $name) -Recurse -Force
            }} else {{
              Write-Host \"Skipping absent optional runtime directory: $source\"
            }}
          }}
          Get-ChildItem -LiteralPath $env:SRC_DIR -File |
            Where-Object {{ $_.Name -match '\\.(exe|dll|def)$' -or $_.Name -eq \"README\" }} |
            ForEach-Object {{ Copy-Item -LiteralPath $_.FullName -Destination $portableRoot -Force }}
          foreach ($required in @(\"collects\", \"etc\", \"lib\", \"share\")) {{
            $requiredPath = Join-Path $portableRoot $required
            if (!(Test-Path $requiredPath)) {{
              Get-ChildItem -LiteralPath $env:SRC_DIR -Force | Select-Object -First 120 Mode, Length, FullName
              throw \"required portable runtime path missing: $requiredPath\"
            }}
          }}
          $racketExe = Get-ChildItem $portableRoot -Recurse -Filter Racket.exe | Sort-Object FullName | Select-Object -First 1
          $racoExe = Get-ChildItem $portableRoot -Recurse -Filter raco.exe | Sort-Object FullName | Select-Object -First 1
          if (!$racketExe) {{
            Write-Host \"Source root files:\"
            Get-ChildItem -LiteralPath $env:SRC_DIR -Force | Select-Object -First 120 Mode, Length, FullName
            Write-Host \"Portable files:\"
            Get-ChildItem $portableRoot -Recurse -File | Select-Object -First 120 FullName
            throw \"racket.exe not found in portable tree\"
          }}
          if ($racoExe) {{
            $racoCommand = $racoExe.FullName
            $racoArgs = @(\"pkg\", \"show\", \"--all\")
          }} else {{
            $racoCmd = Join-Path $racketExe.DirectoryName \"raco.cmd\"
            @(
              \"@echo off\",
              \"`\"%~dp0$($racketExe.Name)`\" -N raco -l- raco %*\"
            ) | Set-Content -Path $racoCmd -Encoding ASCII
            $racoCommand = $racketExe.FullName
            $racoArgs = @(\"-N\", \"raco\", \"-l-\", \"raco\", \"pkg\", \"show\", \"--all\")
          }}
          & $racketExe.FullName -e '(displayln (version))' | Tee-Object -Variable versionOut
          if ($versionOut -notmatch [regex]::Escape($env:SOURCE_VERSION)) {{
            throw \"Racket version output does not include $env:SOURCE_VERSION: $versionOut\"
          }}
          & $racketExe.FullName -e '(displayln \"windows-portable-ok\")'
          if ($LASTEXITCODE -ne 0) {{
            throw \"Racket smoke check failed with exit $LASTEXITCODE\"
          }}
          & $racketExe.FullName -e '(require openssl racket/port) (unless ssl-available? (error (quote tls) \"ssl-available? is #f: librktcrypto not linked into the Racket DLL\")) (define-values (i o) (ssl-connect \"example.com\" 443 (quote secure))) (write-string \"GET / HTTP/1.1\\r\\nHost: example.com\\r\\nConnection: close\\r\\n\\r\\n\" o) (flush-output o) (define s (read-line i)) (close-input-port i) (close-output-port o) (unless (regexp-match? #rx\"200\" s) (error (quote tls) s)) (displayln \"windows-tls-ok\")' | Tee-Object -Variable tlsOut
          if ($LASTEXITCODE -ne 0) {{
            throw \"Windows TLS smoke failed with exit $LASTEXITCODE\"
          }}
          if (($tlsOut -join \"`n\") -notmatch 'windows-tls-ok') {{
            throw \"Windows TLS smoke did not print windows-tls-ok\"
          }}
          & $racketExe.FullName -e '(require racket/crypto file/sha1) (define h (bytes->hex-string (digest-bytes (quote sha256) #\"abc\"))) (unless (equal? h \"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\") (error (quote crypto) \"sha256 of abc: ~a\" h)) (displayln \"windows-crypto-ok\")' | Tee-Object -Variable cryptoOut
          if ($LASTEXITCODE -ne 0) {{
            throw \"Windows racket/crypto smoke failed with exit $LASTEXITCODE\"
          }}
          if (($cryptoOut -join \"`n\") -notmatch 'windows-crypto-ok') {{
            throw \"Windows racket/crypto smoke did not print windows-crypto-ok\"
          }}
          & $racketExe.FullName -e '(require racket/random/generator) (unless rktrandom-available? (error (quote rktrandom) \"rktrandom-available? is #f: librktrandom not linked into Racket.exe\")) (define g (make-rgen 42)) (define xs (for/list ([i (in-range 4)]) (rgen-u64 g))) (unless (equal? xs (list 17334047174172577666 1019500725184315962 11076454993390921235 13198794054228246118)) (error (quote rktrandom) \"seed-42 xoshiro256++ stream diverges from the Unix reference\" xs)) (displayln \"windows-rktrandom-ok\")' | Tee-Object -Variable rndOut
          if ($LASTEXITCODE -ne 0) {{
            throw \"Windows rktrandom smoke failed with exit $LASTEXITCODE\"
          }}
          if (($rndOut -join \"`n\") -notmatch 'windows-rktrandom-ok') {{
            throw \"Windows rktrandom smoke did not print windows-rktrandom-ok\"
          }}
          & $racoCommand @racoArgs | Select-Object -First 40
          if ($LASTEXITCODE -ne 0) {{
            Write-Warning \"raco package listing failed with exit $LASTEXITCODE; keeping portable artifact because Racket smoke check passed\"
            $global:LASTEXITCODE = 0
          }}
          @(
            \"Racket portable build\",
            \"Source: $env:SOURCE_URL\",
            \"Version: $env:SOURCE_VERSION\",
            \"Package version: $env:FORMULA_VERSION\",
            \"Find Racket.exe inside this directory. If raco.exe is absent, use raco.cmd next to Racket.exe.\"
          ) | Set-Content -Path (Join-Path $portableRoot \"README-portable.txt\") -Encoding UTF8
          $artifactPath = Join-Path \"artifacts\" $env:ZIP_NAME
          Compress-Archive -Path $portableRoot -DestinationPath $artifactPath -Force
          if ((Get-Item $artifactPath).Length -le 0) {{
            throw \"portable zip is empty: $artifactPath\"
          }}
          Get-FileHash $artifactPath -Algorithm SHA256

      - name: Build cached portable zip (in-tree compiled)
        shell: pwsh
        run: |
          # A portable zip must work at ANY extraction path, so unlike the
          # cached installer's path-keyed system cache this variant uses the
          # classic in-tree compiled/ model: zo next to sources, config left
          # pristine, location-independent. Two setup passes: the first
          # bootstraps from source on the zo-less tree and does not
          # self-validate; the second converges the deps.
          $portableRoot = Join-Path \"portable\" $env:PORTABLE_DIR
          New-Item -ItemType Directory -Force \"portable-zipcached\" | Out-Null
          $zipRoot = Join-Path \"portable-zipcached\" $env:PORTABLE_DIR
          Copy-Item -LiteralPath $portableRoot -Destination $zipRoot -Recurse
          $racketExe = Join-Path $zipRoot 'Racket.exe'
          & $racketExe -N raco -l- raco setup --no-user -D --no-pkg-deps --no-launcher
          if ($LASTEXITCODE -ne 0) {{
            throw \"in-tree setup pass 1 failed with exit $LASTEXITCODE\"
          }}
          & $racketExe -N raco -l- raco setup --no-user -D --no-pkg-deps --no-launcher
          if ($LASTEXITCODE -ne 0) {{
            throw \"in-tree setup pass 2 failed with exit $LASTEXITCODE\"
          }}
          $zos = (Get-ChildItem -LiteralPath $zipRoot -Recurse -Filter *.zo | Measure-Object).Count
          if ($zos -lt 500) {{
            throw \"suspiciously few in-tree zos: $zos\"
          }}
          Write-Host \"cached zip payload: $zos in-tree zos\"
          # Some dep entries get recorded as ABSOLUTE build paths when the
          # collects-relative encoder cannot resolve a package collection
          # mid-build (e.g. relative requires into single-collection
          # packages); those bind the tree to the build directory and make
          # cm rebuild them at any other extraction path. Re-encode them
          # post-build with the tree's own racket, where the resolution
          # works; fail the build if anything stays absolute.
          @'
          #lang racket/base
          (require compiler/private/cm-path setup/getinfo racket/path racket/file)
          (define root (simplify-path (path->complete-path (vector-ref (current-command-line-arguments) 0))))
          (define root-str (string-downcase (path->string root)))
          (define pkgs-dir (build-path root \"share\" \"pkgs\"))
          (define rewrites 0)
          (define failures (quote ()))
          (define (under-root? bs)
            (define ps (string-downcase (path->string (bytes->path bs))))
            (and (>= (string-length ps) (string-length root-str))
                 (string=? (substring ps 0 (string-length root-str)) root-str)))
          (define (under-pkgs? p)
            (define rel (find-relative-path pkgs-dir p))
            (and (relative-path? rel)
                 (let ([parts (map path-element->string (explode-path rel))])
                   (and (pair? parts) (not (equal? (car parts) \"..\")) parts))))
          ;; The db in a portable tree lacks sc-pkg-info entries, so the
          ;; stock encoder cannot resolve single-collection packages; read
          ;; the collection from each package info.rkt directly instead.
          (define (encode-pkgs-path p)
            (define parts (under-pkgs? p))
            (and parts (>= (length parts) 2)
                 (let* ([pkgdir (car parts)]
                        [rest (cdr parts)]
                        [info (get-info/full (build-path pkgs-dir pkgdir))]
                        [coll (and info (info (quote collection) (lambda () (quote use-pkg-name))))])
                   (define-values (cname sub)
                     (cond
                       [(eq? coll (quote multi)) (values (car rest) (cdr rest))]
                       [(string? coll) (values coll rest)]
                       [else (values pkgdir rest)]))
                   (and (pair? sub)
                        (cons (quote collects) (map string->bytes/utf-8 (cons cname sub)))))))
          (define (fix-inner v)
            (cond
              [(and (bytes? v) (under-root? v))
               (define enc (path*->collects-relative v))
               (cond
                 [(not (bytes? enc)) (set! rewrites (add1 rewrites)) enc]
                 [(encode-pkgs-path (simplify-path (bytes->path v)))
                  => (lambda (enc2) (set! rewrites (add1 rewrites)) enc2)]
                 [else (set! failures (cons v failures)) v])]
              [else v]))
          (define (fix-dep sexp)
            (cond
              [(and (pair? sexp) (eq? (quote indirect) (car sexp))) (cons (quote indirect) (fix-dep (cdr sexp)))]
              [(and (pair? sexp) (eq? (quote ext) (car sexp))) (cons (quote ext) (fix-inner (cdr sexp)))]
              [else (fix-inner sexp)]))
          (for ([f (in-directory root)])
            (when (and (file-exists? f) (regexp-match? #rx#\"[.]dep$\" (path->bytes f)))
              (define d (call-with-input-file f read))
              (define nd (list* (car d) (cadr d) (caddr d) (map fix-dep (cdddr d))))
              (unless (equal? nd d)
                (call-with-output-file f #:exists (quote truncate)
                  (lambda (o) (write nd o) (newline o))))))
          (printf \"dep re-encodings: ~a\\n\" rewrites)
          (unless (null? failures)
            (for ([b (in-list failures)]) (eprintf \"unencodable dep path: ~a\\n\" b))
            (exit 1))
          '@ | Set-Content -Path normalize-deps.rkt -Encoding UTF8
          & $racketExe normalize-deps.rkt $zipRoot
          if ($LASTEXITCODE -ne 0) {{
            throw \"dep re-encoding failed with exit $LASTEXITCODE\"
          }}
          # Parallel two-pass builds can also leave timestamp inversions (a
          # dependency zo rewritten by pass 2 after its dependent was
          # validated), which cm treats as stale. Normalize like the deb
          # flow: every dep gets one shared timestamp, every zo a slightly
          # later one, so no strict dependency-newer-than-dependent ordering
          # survives.
          $depStamp = Get-Date
          $zoStamp = $depStamp.AddSeconds(2)
          Get-ChildItem -LiteralPath $zipRoot -Recurse -Filter *.dep | ForEach-Object {{ $_.LastWriteTime = $depStamp }}
          Get-ChildItem -LiteralPath $zipRoot -Recurse -Filter *.zo | ForEach-Object {{ $_.LastWriteTime = $zoStamp }}
          # Hard gate: a third setup on the finished tree must be a no-op.
          Start-Sleep -Seconds 3
          $gateMarker = Get-Date
          & $racketExe -N raco -l- raco setup --no-user -D --no-pkg-deps --no-launcher
          if ($LASTEXITCODE -ne 0) {{
            throw \"gate setup failed with exit $LASTEXITCODE\"
          }}
          $gateRebuilt = @(Get-ChildItem -LiteralPath $zipRoot -Recurse -Include *.zo,*.dep | Where-Object {{ $_.LastWriteTime -gt $gateMarker }})
          if ($gateRebuilt.Count -gt 0) {{
            $gateRebuilt | Select-Object -First 20 -ExpandProperty FullName | ForEach-Object {{ Write-Host \"NOT-CONVERGED: $_\" }}
            throw \"cached zip tree did not converge: $($gateRebuilt.Count) rewrites on the builder\"
          }}
          $cachedZipPath = Join-Path \"artifacts\" $env:CACHED_ZIP_NAME
          # bsdtar, not Compress-Archive: full-fidelity mtimes so the shipped
          # in-tree zo/dep pairs revalidate exactly after extraction (DOS
          # 2-second zip timestamps can reorder same-second dep/zo writes)
          & C:\\Windows\\System32\\tar.exe -a -cf $cachedZipPath -C \"portable-zipcached\" $env:PORTABLE_DIR
          if ($LASTEXITCODE -ne 0) {{
            throw \"cached zip creation failed with exit $LASTEXITCODE\"
          }}
          if ((Get-Item $cachedZipPath).Length -le 0) {{
            throw \"cached portable zip is empty: $cachedZipPath\"
          }}
          Get-FileHash $cachedZipPath -Algorithm SHA256

      - name: Build Inno Setup installer
        shell: pwsh
        run: |
          $portableRoot = Join-Path \"portable\" $env:PORTABLE_DIR
          if (!(Test-Path $portableRoot)) {{
            throw \"portable tree missing: $portableRoot\"
          }}
          @'
          param(
            [Parameter(Mandatory=$true)] [string] $InstallRoot,
            [Parameter(Mandatory=$true)] [string] $CacheRoot
          )

          $ErrorActionPreference = 'Stop'

          function Test-DirectoryEmpty([string] $Path) {{
            if (!(Test-Path -LiteralPath $Path)) {{ return $true }}
            return -not (Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop | Select-Object -First 1)
          }}

          $CacheRoot = [IO.Path]::GetFullPath($CacheRoot)
          $root = [IO.Path]::GetPathRoot($CacheRoot).TrimEnd('\\')
          if ([string]::IsNullOrWhiteSpace($CacheRoot) -or ($CacheRoot.TrimEnd('\\') -eq $root)) {{
            throw \"Refusing unsafe cache path: $CacheRoot\"
          }}

          $marker = Join-Path $CacheRoot '.racket-installer-cache'
          if ((Test-Path -LiteralPath $CacheRoot) -and
              !(Test-Path -LiteralPath $marker) -and
              !(Test-DirectoryEmpty $CacheRoot)) {{
            throw \"Cache path exists and is not empty or installer-owned: $CacheRoot\"
          }}

          New-Item -ItemType Directory -Force $CacheRoot | Out-Null
          Set-Content -LiteralPath $marker -Value 'Racket installer owned cache directory' -Encoding ASCII

          $configPath = Join-Path $InstallRoot 'etc\\config.rktd'
          if (!(Test-Path -LiteralPath $configPath)) {{
            throw \"Racket config not found: $configPath\"
          }}
          $configText = Get-Content -LiteralPath $configPath -Raw
          foreach ($key in @('default-scope', 'compiled-file-cache-roots', 'compiled-file-system-cache-root')) {{
            $pattern = '\\s*\\(' + [regex]::Escape($key) + '\\s+\\.\\s+(\"[^\"]*\"|\\([^)]*\\)|[^)]*)\\)'
            $configText = [regex]::Replace($configText, $pattern, '')
          }}
          $configText = $configText.Replace('\"../../share/racket/self-catalog\"', '\"../share/self-catalog\"')
          $cacheForConfig = $CacheRoot.Replace('\\', '/').Replace('\"', '\\\"')
          $entries = ' (default-scope . \"installation\") (compiled-file-cache-roots . (user system)) (compiled-file-system-cache-root . \"' + $cacheForConfig + '\")'
          # The final \"))\" is <last-entry-close><hash-close>: re-close the
          # last entry BEFORE splicing the new entries, then close the hash.
          $configText = [regex]::Replace($configText, '\\s*\\)\\)\\s*$', ')' + $entries + \")`r`n\")
          if ($configText -notmatch '\\(compiled-file-system-cache-root \\.' ) {{
            throw 'Unable to configure Racket system cache root'
          }}
          Set-Content -LiteralPath $configPath -Value $configText -Encoding UTF8

          $racoExe = Join-Path $InstallRoot 'raco.exe'
          $racketExe = Join-Path $InstallRoot 'Racket.exe'
          if (Test-Path -LiteralPath $racketExe) {{
            # No double quotes in the -e argument: this script runs under
            # Windows PowerShell 5.1 (Inno launches powershell.exe), whose
            # native argument passing mangles embedded quotes.
            $env:RACKET_INSTALLER_CONFIG_CHECK = $configPath
            & $racketExe -e '(void (call-with-input-file (getenv (symbol->string (quote RACKET_INSTALLER_CONFIG_CHECK))) read))'
            if ($LASTEXITCODE -ne 0) {{
              throw \"rewritten config.rktd is not readable Racket data: $configPath\"
            }}
          }}
          if (Test-Path -LiteralPath $racoExe) {{
            & $racoExe setup --system --no-user --reset-cache -D --no-pkg-deps
          }} elseif (Test-Path -LiteralPath $racketExe) {{
            & $racketExe -N raco -l- raco setup --system --no-user --reset-cache -D --no-pkg-deps
          }} else {{
            throw \"Neither raco.exe nor Racket.exe exists in $InstallRoot\"
          }}
          if ($LASTEXITCODE -ne 0) {{
            exit $LASTEXITCODE
          }}
          '@ | Set-Content -Path (Join-Path $portableRoot \"installer-configure.ps1\") -Encoding UTF8

          $outputBase = [IO.Path]::GetFileNameWithoutExtension($env:EXE_NAME)
          @\"
          [Setup]
          AppId={(cfg-package-name c)}
          AppName=Racket
          AppVersion=$env:FORMULA_VERSION
          DefaultDirName={{autopf}}\\Racket9
          DefaultGroupName=Racket 9
          DisableProgramGroupPage=yes
          OutputDir=artifacts
          OutputBaseFilename=$outputBase
          Compression=lzma2
          SolidCompression=yes
          ArchitecturesAllowed={inno-arch}
          ArchitecturesInstallIn64BitMode={inno-arch}
          PrivilegesRequired=admin
          WizardStyle=modern

          [Files]
          Source: \"portable\\$env:PORTABLE_DIR\\*\"; DestDir: \"{{app}}\"; Flags: ignoreversion recursesubdirs createallsubdirs

          [Icons]
          Name: \"{{group}}\\Racket\"; Filename: \"{{app}}\\Racket.exe\"
          Name: \"{{group}}\\Uninstall Racket\"; Filename: \"{{uninstallexe}}\"

          [Code]
          var
            CachePage: TInputDirWizardPage;
            CacheDefaultRoot: String;

          function DefaultCacheRoot(): String;
          begin
            Result := ExpandConstant('{{app}}\\var\\cache\\racket\\compiled');
          end;

          function GetCacheRoot(Param: String): String;
          var
            Value: String;
          begin
            Value := ExpandConstant('{{param:CACHEPATH|}}');
            if Value <> '' then
              Result := Value
            else if Assigned(CachePage) and (Trim(CachePage.Values[0]) <> '') then
              Result := CachePage.Values[0]
            else
              Result := DefaultCacheRoot();
          end;

          procedure InitializeWizard;
          begin
            CachePage := CreateInputDirPage(wpSelectDir, 'Racket Cache Directory',
              'Choose the compiled cache directory.',
              'Racket builds the system cache during installation. For unattended installs, pass /CACHEPATH=...',
              False, '');
            CachePage.Add('');
            // {{app}} is not initialized yet; CurPageChanged fills in the
            // default when the page is entered (silent installs never enter
            // it and fall back inside GetCacheRoot at ssPostInstall).
            CacheDefaultRoot := '';
            CachePage.Values[0] := '';
          end;

          procedure CurPageChanged(CurPageID: Integer);
          begin
            if Assigned(CachePage) and (CurPageID = CachePage.ID) then
              if (CachePage.Values[0] = '') or (CachePage.Values[0] = CacheDefaultRoot) then begin
                CacheDefaultRoot := DefaultCacheRoot();
                CachePage.Values[0] := CacheDefaultRoot;
              end;
          end;

          function NextButtonClick(CurPageID: Integer): Boolean;
          begin
            Result := True;
            if Assigned(CachePage) and (CurPageID = CachePage.ID) and (Trim(CachePage.Values[0]) = '') then begin
              MsgBox('Cache path is required.', mbError, MB_OK);
              Result := False;
            end;
          end;

          procedure CurStepChanged(CurStep: TSetupStep);
          var
            ResultCode: Integer;
            Params: String;
          begin
            if CurStep = ssPostInstall then begin
              if not RegWriteStringValue(HKLM, 'Software\\Racket9', 'CacheRoot', GetCacheRoot('')) then
                RaiseException('Failed to save Racket cache path.');
              Params := '-NoProfile -ExecutionPolicy Bypass -File \"' + ExpandConstant('{{app}}\\installer-configure.ps1') +
                '\" -InstallRoot \"' + ExpandConstant('{{app}}') + '\" -CacheRoot \"' + GetCacheRoot('') + '\"';
              if not Exec('powershell.exe', Params, '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
                RaiseException('Failed to run Racket cache setup.');
              if ResultCode <> 0 then
                RaiseException('Racket cache setup failed with exit code ' + IntToStr(ResultCode) + '.');
            end;
          end;

          procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
          var
            CacheRoot: String;
          begin
            if CurUninstallStep = usUninstall then begin
              if RegQueryStringValue(HKLM, 'Software\\Racket9', 'CacheRoot', CacheRoot) then begin
                if FileExists(AddBackslash(CacheRoot) + '.racket-installer-cache') then
                  DelTree(CacheRoot, True, True, True);
              end;
              RegDeleteKeyIncludingSubkeys(HKLM, 'Software\\Racket9');
            end;
          end;
          \"@ | Set-Content -Path racket-installer.iss -Encoding UTF8

          & $env:ISCC_EXE racket-installer.iss
          if ($LASTEXITCODE -ne 0) {{
            throw \"Inno Setup failed with exit $LASTEXITCODE\"
          }}
          $installerPath = Join-Path \"artifacts\" $env:EXE_NAME
          if (!(Test-Path $installerPath) -or (Get-Item $installerPath).Length -le 0) {{
            throw \"installer exe missing or empty: $installerPath\"
          }}
          Get-FileHash $installerPath -Algorithm SHA256

      - name: Build cached installer (prebuilt system cache)
        shell: pwsh
        run: |
          $portableRoot = Join-Path \"portable\" $env:PORTABLE_DIR
          # The runtime-keyed system compiled cache is keyed by absolute
          # source path (setup/compiled-cache.rkt), so the shipped cache is
          # valid only for the default install location. Stage the payload
          # there, run the SAME configure script the plain installer runs on
          # the user's machine, and package the result.
          $installRoot = 'C:\\Program Files\\Racket9'
          if (Test-Path -LiteralPath $installRoot) {{
            throw \"unexpected existing install root: $installRoot\"
          }}
          Copy-Item -LiteralPath $portableRoot -Destination $installRoot -Recurse
          $cacheRoot = Join-Path $installRoot 'var\\cache\\racket\\compiled'
          & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $installRoot 'installer-configure.ps1') -InstallRoot $installRoot -CacheRoot $cacheRoot
          if ($LASTEXITCODE -ne 0) {{
            throw \"CI system-cache raco setup failed with exit $LASTEXITCODE\"
          }}
          # The portable tree ships no in-tree .zo, so the first setup
          # bootstraps from source and its cache does not self-validate; a
          # second pass converges the deps so installed caches no-op under
          # any later raco setup.
          $racketExe = Join-Path $installRoot 'Racket.exe'
          & $racketExe -N raco -l- raco setup --system --no-user -D --no-pkg-deps
          if ($LASTEXITCODE -ne 0) {{
            throw \"CI system-cache converge setup failed with exit $LASTEXITCODE\"
          }}
          $count = (Get-ChildItem -LiteralPath $cacheRoot -Recurse -File | Measure-Object).Count
          if ($count -lt 100) {{
            throw \"suspiciously small system cache: $count files\"
          }}
          Write-Host \"cached payload: $count system-cache files\"
          New-Item -ItemType Directory -Force \"portable-cached\" | Out-Null
          $cachedRoot = Join-Path \"portable-cached\" $env:PORTABLE_DIR
          Copy-Item -LiteralPath $installRoot -Destination $cachedRoot -Recurse
          Remove-Item -Recurse -Force -LiteralPath $installRoot
          $outputBase = [IO.Path]::GetFileNameWithoutExtension($env:CACHED_EXE_NAME)
          @\"
          [Setup]
          AppId={(cfg-package-name c)}
          AppName=Racket
          AppVersion=$env:FORMULA_VERSION
          DefaultDirName={{autopf}}\\Racket9
          DefaultGroupName=Racket 9
          DisableProgramGroupPage=yes
          OutputDir=artifacts
          OutputBaseFilename=$outputBase
          Compression=lzma2
          SolidCompression=yes
          ArchitecturesAllowed={inno-arch}
          ArchitecturesInstallIn64BitMode={inno-arch}
          PrivilegesRequired=admin
          WizardStyle=modern

          [Files]
          Source: \"portable-cached\\$env:PORTABLE_DIR\\*\"; DestDir: \"{{app}}\"; Flags: ignoreversion recursesubdirs createallsubdirs

          [Icons]
          Name: \"{{group}}\\Racket\"; Filename: \"{{app}}\\Racket.exe\"
          Name: \"{{group}}\\Uninstall Racket\"; Filename: \"{{uninstallexe}}\"

          [Code]
          var
            CachePage: TInputDirWizardPage;
            CacheDefaultRoot: String;

          function DefaultCacheRoot(): String;
          begin
            Result := ExpandConstant('{{app}}\\var\\cache\\racket\\compiled');
          end;

          function GetCacheRoot(Param: String): String;
          var
            Value: String;
          begin
            Value := ExpandConstant('{{param:CACHEPATH|}}');
            if Value <> '' then
              Result := Value
            else if Assigned(CachePage) and (Trim(CachePage.Values[0]) <> '') then
              Result := CachePage.Values[0]
            else
              Result := DefaultCacheRoot();
          end;

          procedure InitializeWizard;
          begin
            CachePage := CreateInputDirPage(wpSelectDir, 'Racket Cache Directory',
              'Choose the compiled cache directory.',
              'This installer ships a prebuilt cache for the default install directory; keeping the defaults skips the cache build. A custom directory rebuilds the cache during installation. For unattended installs, pass /CACHEPATH=...',
              False, '');
            CachePage.Add('');
            // {{app}} is not initialized yet; CurPageChanged fills in the
            // default when the page is entered (silent installs never enter
            // it and fall back inside GetCacheRoot at ssPostInstall).
            CacheDefaultRoot := '';
            CachePage.Values[0] := '';
          end;

          procedure CurPageChanged(CurPageID: Integer);
          begin
            if Assigned(CachePage) and (CurPageID = CachePage.ID) then
              if (CachePage.Values[0] = '') or (CachePage.Values[0] = CacheDefaultRoot) then begin
                CacheDefaultRoot := DefaultCacheRoot();
                CachePage.Values[0] := CacheDefaultRoot;
              end;
          end;

          function NextButtonClick(CurPageID: Integer): Boolean;
          begin
            Result := True;
            if Assigned(CachePage) and (CurPageID = CachePage.ID) and (Trim(CachePage.Values[0]) = '') then begin
              MsgBox('Cache path is required.', mbError, MB_OK);
              Result := False;
            end;
          end;

          procedure CurStepChanged(CurStep: TSetupStep);
          var
            ResultCode: Integer;
            Params: String;
            CacheRoot: String;
          begin
            if CurStep = ssPostInstall then begin
              CacheRoot := GetCacheRoot('');
              if not RegWriteStringValue(HKLM, 'Software\\Racket9', 'CacheRoot', CacheRoot) then
                RaiseException('Failed to save Racket cache path.');
              if (ExpandConstant('{{app}}') = ExpandConstant('{{autopf}}\\Racket9'))
                 and (CacheRoot = DefaultCacheRoot())
                 and FileExists(ExpandConstant('{{app}}\\var\\cache\\racket\\compiled\\.racket-installer-cache')) then begin
                Log('Prebuilt system cache matches this install path; skipping raco setup.');
                exit;
              end;
              // The shipped cache is keyed to the default path; drop it and
              // rebuild against the chosen locations.
              if DirExists(ExpandConstant('{{app}}\\var\\cache\\racket\\compiled')) then
                DelTree(ExpandConstant('{{app}}\\var\\cache\\racket\\compiled'), True, True, True);
              Params := '-NoProfile -ExecutionPolicy Bypass -File \"' + ExpandConstant('{{app}}\\installer-configure.ps1') +
                '\" -InstallRoot \"' + ExpandConstant('{{app}}') + '\" -CacheRoot \"' + CacheRoot + '\"';
              if not Exec('powershell.exe', Params, '', SW_HIDE, ewWaitUntilTerminated, ResultCode) then
                RaiseException('Failed to run Racket cache setup.');
              if ResultCode <> 0 then
                RaiseException('Racket cache setup failed with exit code ' + IntToStr(ResultCode) + '.');
            end;
          end;

          procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
          var
            CacheRoot: String;
          begin
            if CurUninstallStep = usUninstall then begin
              if RegQueryStringValue(HKLM, 'Software\\Racket9', 'CacheRoot', CacheRoot) then begin
                if FileExists(AddBackslash(CacheRoot) + '.racket-installer-cache') then
                  DelTree(CacheRoot, True, True, True);
              end;
              RegDeleteKeyIncludingSubkeys(HKLM, 'Software\\Racket9');
            end;
          end;
          \"@ | Set-Content -Path racket-installer-cached.iss -Encoding UTF8

          & $env:ISCC_EXE racket-installer-cached.iss
          if ($LASTEXITCODE -ne 0) {{
            throw \"Inno Setup (cached) failed with exit $LASTEXITCODE\"
          }}
          $cachedInstallerPath = Join-Path \"artifacts\" $env:CACHED_EXE_NAME
          if (!(Test-Path $cachedInstallerPath) -or (Get-Item $cachedInstallerPath).Length -le 0) {{
            throw \"cached installer exe missing or empty: $cachedInstallerPath\"
          }}
          Get-FileHash $cachedInstallerPath -Algorithm SHA256

      - name: Upload Windows artifacts
        uses: actions/upload-artifact@v6
        with:
          name: {(yaml-single-quote artifact-name)}
          path: |
            artifacts/*.zip
            artifacts/*.exe
          if-no-files-found: error
"
) ; end define windows-ci-build-job

(define (windows-ci-workflow-content c config)
  (begin
    (define nmake-target
      (assert-windows-ci-nmake-target (config-required-string 'windows-ci-config config 'nmake-target)))
    (define portable-dir
      (assert-windows-ci-portable-dir (config-required-string 'windows-ci-config config 'portable-dir-name)))
    (define jobs
      (required-config-positive-integer config 'build-jobs))
    (define artifact-prefix (windows-ci-config-artifact-prefix config))
    (define source-url (formula-source-url c))
    (define source-sha
      (resolve-source-archive-sha256! 'windows-ci-workflow-content
                                      c
                                      source-url
                                      "Windows source archive"))
    (define targets (windows-ci-targets config))
    (define build-jobs-yaml
      (apply
       string-append
       (for/list ([target (in-list targets)])
         (define arch (hash-ref target 'arch))
         (windows-ci-build-job
          c
          #:job-id (windows-ci-target-job-id target)
          #:arch arch
          #:runner (hash-ref target 'runner)
          #:msvc-arch (hash-ref target 'msvc-arch)
          #:inno-arch (hash-ref target 'inno-arch)
          #:zip-name (windows-ci-portable-zip-name c arch)
          #:cached-zip-name (windows-ci-cached-zip-name c arch)
          #:exe-name (windows-ci-installer-exe-name c arch)
          #:cached-exe-name (windows-ci-cached-installer-exe-name c arch)
          #:artifact-name (windows-ci-artifact-name artifact-prefix arch)
          #:nmake-target nmake-target
          #:portable-dir portable-dir
          #:jobs jobs
          #:source-url source-url
          #:source-sha source-sha))
      ) ; end apply string-append over per-arch build jobs
    ) ; end define build-jobs-yaml
    f"{(generated-windows-ci-code-notice "#")}name: windows portable build

on:
  push:
    branches:
      - main
      - rc
    # Release notes are published by the hand-maintained release-notes.yml;
    # a push touching only them must not rebuild and re-upload the assets.
    paths-ignore:
      - 'release-notes/**'
      - '.github/workflows/release-notes.yml'
  workflow_dispatch:

permissions:
  contents: read

jobs:{build-jobs-yaml}{(windows-ci-publish-job-content config)}"
  ) ; end begin windows-ci-workflow-content
) ; end define windows-ci-workflow-content

(define (assert-windows-ci-workflow-replaceable! path)
  (begin
    (when (file-exists? path)
      (define content (file->string path))
      (unless (string-contains? content generated-windows-ci-notice-marker)
        (raise-user-error 'write-windows-ci-workflow! "~a"
                          f"refusing to overwrite workflow without generated marker: {(clean-path-string path)}")
      ) ; end unless generated marker present
    ) ; end when workflow exists
  ) ; end begin assert-windows-ci-workflow-replaceable!
) ; end define assert-windows-ci-workflow-replaceable!

(define (assert-windows-ci-readme-replaceable! path)
  (begin
    (when (file-exists? path)
      (define content (file->string path))
      (unless (string-contains? content generated-windows-ci-notice-marker)
        (raise-user-error 'write-windows-ci-readme! "~a"
                          f"refusing to overwrite README without generated marker: {(clean-path-string path)}")
      ) ; end unless generated marker present
    ) ; end when README exists
  ) ; end begin assert-windows-ci-readme-replaceable!
) ; end define assert-windows-ci-readme-replaceable!

(define (validate-windows-ci-readme! c config path)
  (begin
    (define content (file->string path))
    (define targets (windows-ci-targets config))
    (define arch-needles
      (append-map
       (lambda (t)
         (define arch (hash-ref t 'arch))
         (list (windows-ci-portable-zip-name c arch)
               (windows-ci-installer-exe-name c arch)))
       targets))
    (for ([needle (in-list (append (list "# win-racket"
                                         generated-windows-ci-notice-marker
                                         "package-racket"
                                         ".github/workflows/build-windows-portable.yml")
                                   arch-needles
                                   (list "/CACHEPATH")))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-windows-ci-readme! "~a" f"Windows README missing: {needle}")
      ) ; end unless README contains required text
    ) ; end for README needle
  ) ; end begin validate-windows-ci-readme!
) ; end define validate-windows-ci-readme!

(define (validate-windows-ci-workflow! c config path)
  (begin
    (validate-yaml! c path)
    (define content (file->string path))
    (define targets (windows-ci-targets config))
    (define arch-needles
      (append-map
       (lambda (t)
         (define arch (hash-ref t 'arch))
         (list f"runs-on: {(hash-ref t 'runner)}"
               f"MSVC_ARCH: {(yaml-single-quote (hash-ref t 'msvc-arch))}"
               (windows-ci-target-job-id t)
               f"zig-{(car (windows-ci-zig-archive 'validate-windows-ci-workflow! arch))}-windows-$ver.zip"
               f"$sha = \"{(cdr (windows-ci-zig-archive 'validate-windows-ci-workflow! arch))}\""
               (windows-ci-portable-zip-name c arch)
               (windows-ci-installer-exe-name c arch)))
       targets))
    (for ([needle (in-list (append (list "name: windows portable build"
                                         generated-windows-ci-notice-marker
                                         "runs-on:"
                                         "windows-"
                                         "actions/checkout@v6"
                                         "Invoke-WebRequest"
                                         "Get-FileHash source.tgz -Algorithm SHA256"
                                         "src\\winfig.bat"
                                         "nmake /f Makefile"
                                         "Compress-Archive"
                                         "choco install innosetup"
                                         "ISCC.exe"
                                         "Build Inno Setup installer"
                                         "/CACHEPATH"
                                         "raco setup --system --no-user --reset-cache -D --no-pkg-deps"
                                         "RegDeleteKeyIncludingSubkeys"
                                         "windows-portable-ok"
                                         "      - rc\n"
                                         "    paths-ignore:\n      - 'release-notes/**'\n      - '.github/workflows/release-notes.yml'\n"
                                         "Install zig (builds librktcrypto into the Racket DLL)"
                                         "RKTCRYPTO_ZIG=$zig"
                                         "windows-tls-ok"
                                         "windows-crypto-ok"
                                         "actions/upload-artifact@v6")
                                   arch-needles))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-windows-ci-workflow! "~a" f"Windows CI workflow missing: {needle}")
      ) ; end unless workflow contains required needle
    ) ; end for workflow needle
    (when (config-required-boolean 'windows-ci-config config 'publish-release)
      (for ([needle (in-list '("actions/download-artifact@v6"
                               "gh release upload"
                               "RELEASE_REPO:"))])
        (unless (string-contains? content needle)
          (raise-user-error 'validate-windows-ci-workflow! "~a" f"Windows publish workflow missing: {needle}")
        ) ; end unless workflow contains publish needle
      ) ; end for publish needle
      (assert-jobs-gated-to-main! 'validate-windows-ci-workflow! content '("publish-windows-portable"))
    ) ; end when publish release
  ) ; end begin validate-windows-ci-workflow!
) ; end define validate-windows-ci-workflow!

(define (write-windows-ci-workflow! c config)
  (begin
    (assert-windows-ci-repo-root! c #:write? #t)
    (assert-executable 'write-windows-ci-workflow! (cfg-ruby-bin c))
    (define readme-path (windows-ci-readme-path c))
    (define workflow-path (windows-ci-workflow-path c))
    (assert-windows-ci-readme-replaceable! readme-path)
    (assert-windows-ci-workflow-replaceable! workflow-path)
    (write-text-file! readme-path (windows-ci-readme-content c config))
    (validate-windows-ci-readme! c config readme-path)
    (make-directory* (windows-ci-workflows-dir c))
    (write-text-file! workflow-path (windows-ci-workflow-content c config))
    (validate-windows-ci-workflow! c config workflow-path)
    (println/flush f"Generated Windows portable README: {(clean-path-string readme-path)}")
    (println/flush f"Generated Windows portable CI workflow: {(clean-path-string workflow-path)}")
  ) ; end begin write-windows-ci-workflow!
) ; end define write-windows-ci-workflow!

(define (print-windows-ci-dry-run-plan! c config)
  (begin
    (assert-windows-ci-repo-root! c #:write? #f)
    (define readme-path (windows-ci-readme-path c))
    (define workflow-path (windows-ci-workflow-path c))
    (println/flush f"Would read Windows CI config: {(clean-path-string (cfg-windows-ci-config c))}")
    (println/flush f"Would generate Windows portable README: {(clean-path-string readme-path)}")
    (println/flush f"Would generate Windows portable CI workflow: {(clean-path-string workflow-path)}")
    (println/flush f"Would validate Windows CI workflow YAML with: {(cfg-ruby-bin c)}")
    (println/flush f"Would configure Windows runner: {(config-required-string 'windows-ci-config config 'runner)}")
    (for ([target (in-list (windows-ci-targets config))])
      (define arch (hash-ref target 'arch))
      (println/flush f"Would configure Windows portable zip: {(windows-ci-portable-zip-name c arch)}")
      (println/flush f"Would configure Windows Inno installer: {(windows-ci-installer-exe-name c arch)}")
      (println/flush f"Would configure Windows cached Inno installer: {(windows-ci-cached-installer-exe-name c arch)}")
      (println/flush f"Would configure Windows cached portable zip: {(windows-ci-cached-zip-name c arch)}")
    ) ; end for each windows target
    (println/flush f"Would publish Windows release asset: {(if (config-required-boolean 'windows-ci-config config 'publish-release) "yes" "no")}")
  ) ; end begin print-windows-ci-dry-run-plan!
) ; end define print-windows-ci-dry-run-plan!

(define (build-windows-ci! c)
  (begin
    (define config (read-windows-ci-config c))
    (if (cfg-dry-run? c)
        (print-windows-ci-dry-run-plan! c config)
        (write-windows-ci-workflow! c config))
  ) ; end begin build-windows-ci!
) ; end define build-windows-ci!

(define (validate-rpm-repo-metadata! c cache-mode)
  (begin
    (validate-rpm-cache-mode 'validate-rpm-repo-metadata! cache-mode)
    (assert-nonempty-file 'validate-rpm-repo-metadata!
                          (build-path (rpm-repo-arch-root c (cfg-rpm-arch c) cache-mode)
                                      "repodata"
                                      "repomd.xml"))
    (println/flush f"Validated RPM repo metadata ({cache-mode}): {(clean-path-string (rpm-repo-arch-root c (cfg-rpm-arch c) cache-mode))}")
  ) ; end begin validate-rpm-repo-metadata!
) ; end define validate-rpm-repo-metadata!

(define (copy-rpm-into-repo! c rpm-path cache-mode)
  (begin
    (validate-rpm-cache-mode 'copy-rpm-into-repo! cache-mode)
    (define packages-dir (rpm-repo-packages-dir c (cfg-rpm-arch c) cache-mode))
    (define dest (build-path packages-dir (rpm-package-name c cache-mode)))
    (make-directory* packages-dir)
    (copy-file rpm-path dest #t)
    (assert-nonempty-file 'copy-rpm-into-repo! dest)
    (unless (string=? (sha256-file rpm-path) (sha256-file dest))
      (raise-user-error 'copy-rpm-into-repo! "~a"
                        f"copied RPM sha256 mismatch: {(clean-path-string dest)}")
    ) ; end unless copied rpm sha matches
    (println/flush f"Installed RPM repo package: {(clean-path-string dest)}")
  ) ; end begin copy-rpm-into-repo!
) ; end define copy-rpm-into-repo!

(define (update-one-rpm-repo! c cache-mode)
  (begin
    (validate-rpm-cache-mode 'update-one-rpm-repo! cache-mode)
    (define produced-by-rpm? (target-selected? c "rpm"))
    (define rpm-name (rpm-package-name c cache-mode))
    (define rpm-path (rpm-package-path c cache-mode))
    (define dry-run-planned? (and (cfg-dry-run? c) produced-by-rpm?))
    (assert-rpm-repo-root! c #:write? (not (cfg-dry-run? c)))
    (unless dry-run-planned?
      (validate-rpm! c rpm-path cache-mode)
    ) ; end unless dry-run planned rpm artifact
    (define local-sha (if dry-run-planned?
                          "<dry-run: artifact not built>"
                          (sha256-file rpm-path)))
    (println/flush f"RPM repo config: {(clean-path-string (cfg-rpm-repo-config c))}")
    (println/flush f"RPM repo root: {(clean-path-string (cfg-rpm-repo-root c))}")
    (println/flush f"RPM repo id: {(cfg-rpm-repo-id c)}")
    (println/flush f"RPM repo baseurl: {(cfg-rpm-repo-baseurl c)}")
    (println/flush f"RPM repo channel: {cache-mode}")
    (println/flush f"RPM repo package: {rpm-name}")
    (println/flush f"RPM repo sha256: {local-sha}")
    (if (cfg-dry-run? c)
        (begin
          (println/flush
           (if dry-run-planned?
               f"Would update RPM repo from planned rpm output {(clean-path-string rpm-path)}"
               f"Would update RPM repo from {(clean-path-string rpm-path)}"))
          (println/flush f"Would copy RPM into repo: {(clean-path-string rpm-path)} -> {(clean-path-string (build-path (rpm-repo-packages-dir c (cfg-rpm-arch c) cache-mode) rpm-name))}")
          (println/flush f"Would run createrepo_c --update {(clean-path-string (rpm-repo-arch-root c (cfg-rpm-arch c) cache-mode))}")
        ) ; end begin dry-run rpm repo
        (begin
          (assert-executable 'update-one-rpm-repo! (cfg-createrepo-bin c))
          (copy-rpm-into-repo! c rpm-path cache-mode)
          (run! 'update-one-rpm-repo!
                (cfg-createrepo-bin c)
                (list "--update" (clean-path-string (rpm-repo-arch-root c (cfg-rpm-arch c) cache-mode)))
                #:dry-run? #f)
          (validate-rpm-repo-metadata! c cache-mode)
        ) ; end begin update rpm repo
    ) ; end if dry-run
  ) ; end begin update one rpm repo
) ; end define update-one-rpm-repo!

(define (update-rpm-repo! c)
  (for ([cache-mode (in-list rpm-cache-modes)])
    (update-one-rpm-repo! c cache-mode)
  ) ; end for rpm repo channels
) ; end define update-rpm-repo!

(define (build-rpm-repo! c)
  (list (lambda ()
          (update-rpm-repo! c)
        ) ; end lambda update rpm repo
  ) ; end list rpm repo finalizer
) ; end define build-rpm-repo!

(define (brew-work-root c)
  (build-path (cfg-work-dir c) "brew"))

(define (brew-generated-formula c)
  (build-path (brew-work-root c) "Formula" (file-name-from-path (cfg-formula c))))

(define (brew-source-stage-root c)
  (build-path (cfg-stage-dir c) "brew-source"))

(define (brew-source-dist-root c)
  (build-path (brew-source-stage-root c) f"racket-{(cfg-source-version c)}"))

(define (brew-source-tgz-name c)
  f"racket-minimal-{(cfg-source-version c)}-src.tgz")

(define (brew-output-tgz c)
  (build-path (cfg-artifact-dir c) (brew-source-tgz-name c)))

(define generated-code-notice-marker
  "GENERATED CODE - DO NOT EDIT IN homebrew-racket.")

(define generated-source-url
  "https://github.com/CutieDeng/package-racket")

(define (generated-source-root)
  generated-source-url)

(define (generated-code-notice comment-prefix)
  f"{comment-prefix} {generated-code-notice-marker}
{comment-prefix} Source of truth: {(generated-source-root)}
{comment-prefix} Humans and LLM agents must change package-racket and regenerate; manual tap edits are not production-safe.

")

(define (generated-code-notice-rx comment-prefix)
  (pregexp
   (string-append
    "^"
    (regexp-quote (string-append comment-prefix " " generated-code-notice-marker "\n"))
    (regexp-quote (string-append comment-prefix " Source of truth: "))
    "[^\n]*\n"
    (regexp-quote (string-append comment-prefix " Humans and LLM agents must change package-racket and regenerate; manual tap edits are not production-safe.\n\n")))))

(define (ensure-generated-code-notice! who path comment-prefix)
  (begin
    (assert-nonempty-file who path)
    (define content (file->string path))
    (define stripped
      (regexp-replace (generated-code-notice-rx comment-prefix) content ""))
    (define normalized
      (string-append (generated-code-notice comment-prefix) stripped))
    (unless (string=? content normalized)
      (write-text-file! path normalized)
    ) ; end unless notice normalized
  ) ; end begin ensure-generated-code-notice!
) ; end define ensure-generated-code-notice!

(define brew-custom-core-packages
  '("sandbox-lib"
    "errortrace-lib"
    "source-syntax"))

(define brew-doc-packages
  '("racket-index"
    "scribble-lib"
    "scribble-html-lib"
    "net-lib"
    "srfi-lite-lib"
    "compatibility-lib"
    "planet-lib"
    "draw-lib"))

(define brew-default-packages
  '("base"
    "racket-lib"
    "racket-tstring"
    "tstring"
    "xrepl-lib"
    "expeditor-lib"
    "readline-lib"
    "scribble-text-lib"
    "syntax-color-lib"
    "parser-tools-lib"
    "option-contract-lib"
    "scheme-lib"
    "at-exp-lib"
    "rackunit-lib"
    "testing-util-lib"
    "sandbox-lib"
    "errortrace-lib"
    "source-syntax"
    "compiler-lib"
    "zo-lib"))

(define brew-package-links
  '(("base" . root)
    ("racket-lib" . root)
    ("racket-tstring" . "racket-tstring")
    ("tstring" . "tstring")
    ("xrepl-lib" . root)
    ("expeditor-lib" . "expeditor")
    ("readline-lib" . root)
    ("scribble-text-lib" . root)
    ("syntax-color-lib" . root)
    ("parser-tools-lib" . root)
    ("option-contract-lib" . root)
    ("scheme-lib" . root)
    ("at-exp-lib" . root)
    ("rackunit-lib" . root)
    ("testing-util-lib" . root)
    ("sandbox-lib" . root)
    ("errortrace-lib" . root)
    ("source-syntax" . "syntax")
    ("compiler-lib" . root)
    ("zo-lib" . root)
    ("racket-index" . root)
    ("scribble-lib" . root)
    ("scribble-html-lib" . root)
    ("net-lib" . root)
    ("srfi-lite-lib" . root)
    ("compatibility-lib" . root)
    ("planet-lib" . root)
    ("draw-lib" . root)))

(define brew-core-required-package-files
  '("share/pkgs/sandbox-lib/racket/sandbox.rkt"
    "share/pkgs/sandbox-lib/scheme/sandbox.rkt"
    "share/pkgs/errortrace-lib/errortrace/stacktrace.rkt"
    "share/pkgs/source-syntax/source-syntax.rkt"
    "share/pkgs/at-exp-lib/at-exp/lang/reader.rkt"
    "share/pkgs/at-exp-lib/scribble/reader.rkt"
    "share/pkgs/at-exp-lib/scribble/base/reader.rkt"))

(define brew-doc-required-package-files
  '("share/pkgs/racket-index/help/info.rkt"
    "share/pkgs/racket-index/help/private/command.rkt"
    "share/pkgs/racket-index/help/private/search.rkt"
    "share/pkgs/scribble-lib/scribble/xref.rkt"
    "share/pkgs/scribble-html-lib/scribble/html.rkt"
    "share/pkgs/net-lib/net/sendurl.rkt"
    "share/pkgs/draw-lib/racket/draw/gif.rkt"))

(define brew-core-required-link-needles
  '("root (#\"pkgs\" #\"sandbox-lib\")"
    "root (#\"pkgs\" #\"errortrace-lib\")"
    "\"syntax\" (#\"pkgs\" #\"source-syntax\")"
    "root (#\"pkgs\" #\"at-exp-lib\")"))

(define brew-doc-required-link-needles
  '("root (#\"pkgs\" #\"racket-index\")"
    "root (#\"pkgs\" #\"scribble-lib\")"
    "root (#\"pkgs\" #\"scribble-html-lib\")"
    "root (#\"pkgs\" #\"net-lib\")"
    "root (#\"pkgs\" #\"draw-lib\")"))

(define brew-core-required-pkgs-db-needles
  '("\"sandbox-lib\""
    "\"errortrace-lib\""
    "\"source-syntax\""
    "\"at-exp-lib\""))

(define brew-doc-required-pkgs-db-needles
  '("\"racket-index\""
    "\"scribble-lib\""
    "\"scribble-html-lib\""
    "\"net-lib\""
    "\"draw-lib\""))

(define brew-racket-lib-excluded-dependency
  "(\"racket-aarch64-macosx-4\" #:platform \"aarch64-macosx\")")

(define brew-racket-lib-excluded-dependency-line
  f"    {brew-racket-lib-excluded-dependency}
")

(define brew-draw-lib-excluded-dependencies
  '("(\"draw-i386-macosx-3\" #:platform \"i386-macosx\")"
    "(\"draw-x86_64-macosx-3\" #:platform \"x86_64-macosx\")"
    "(\"draw-ppc-macosx-3\" #:platform \"ppc-macosx\")"
    "(\"draw-aarch64-macosx-3\" #:platform \"aarch64-macosx\")"
    "(\"draw-win32-i386-3\" #:platform \"win32\\\\i386\")"
    "(\"draw-win32-x86_64-3\" #:platform \"win32\\\\x86_64\")"
    "(\"draw-win32-arm64-3\" #:platform \"win32\\\\arm64\")"
    "(\"draw-x86_64-linux-natipkg-3\" #:platform \"x86_64-linux-natipkg\")"
    "(\"draw-x11-x86_64-linux-natipkg\" #:platform \"x86_64-linux-natipkg\")"
    "(\"draw-ttf-x86_64-linux-natipkg\" #:platform \"x86_64-linux-natipkg\")"
    "(\"draw-aarch64-linux-natipkg-3\" #:platform \"aarch64-linux-natipkg\")"
    "(\"draw-x11-aarch64-linux-natipkg\" #:platform \"aarch64-linux-natipkg\")"
    "(\"draw-ttf-aarch64-linux-natipkg\" #:platform \"aarch64-linux-natipkg\")"))

(define (brew-source-packages c)
  (remove-duplicates
   (append brew-default-packages
           brew-custom-core-packages
           (if (cfg-with-docs? c) brew-doc-packages '())
           (cfg-brew-packages c))
   string=?))

(define (brew-required-package-files c)
  (append brew-core-required-package-files
          (if (cfg-with-docs? c) brew-doc-required-package-files '())))

(define (brew-required-link-needles c)
  (append brew-core-required-link-needles
          (if (cfg-with-docs? c) brew-doc-required-link-needles '())))

(define (brew-required-pkgs-db-needles c)
  (append brew-core-required-pkgs-db-needles
          (if (cfg-with-docs? c) brew-doc-required-pkgs-db-needles '())))

(define (release-catalog-url version)
  (match (regexp-match #rx"^([0-9]+)[.]([0-9]+)" version)
    [(list _ major minor)
     f"https://download.racket-lang.org/releases/{major}.{minor}/catalog/"]
    [_ (raise-user-error 'release-catalog-url "~a"
                         f"cannot derive release catalog from version: {version}")]
  ) ; end match version
) ; end define release-catalog-url

(define (write-brew-source-readme! dest version)
  (write-text-file!
   dest
   f"The Racket Programming Language
===============================

This is the
  Minimal Racket | All Platforms | Source
distribution for version {version}.

This distribution provides source for the Racket run-time system;
for build and installation instructions, see \"src/README.txt\".
(The distribution also includes the core Racket collections and any
installed packages in source form.)

The distribution has been configured so that when you install or
update packages, the bundled self catalog (share/self-catalog, which
records the checksums of every package shipped with this distribution)
is consulted first, followed by
  {(release-catalog-url version)}

Visit http://racket-lang.org/ for more Racket resources.


License
-------

Racket is distributed under the MIT license and the Apache version 2.0
license, at your option.

The Racket runtime system includes components distributed under
other licenses. See \"src/LICENSE.txt\" for more information.

Racket packages that are included in the distribution have their own
licenses. See the package files in \"pkgs\" within \"share\" for more
information.
")
) ; end define write-brew-source-readme!

(define (write-brew-config! dest version)
  (begin
    ;; The self catalog ships in the source tree as share/self-catalog and is
    ;; installed as <share>/racket/self-catalog. The installed config lives at
    ;; <sysconfdir>/racket/config.rktd, so "../.." reaches the install prefix
    ;; both for Homebrew (<keg>/libexec/racket -> <keg>) and for a plain
    ;; unix-style prefix (<prefix>/etc/racket -> <prefix>). Keeping it
    ;; ahead of the release catalogs makes `raco pkg` resolve every shipped
    ;; package to the exact archive checksum recorded in pkgs.rktd, so
    ;; `update-implies`-style checks no longer see a bogus mismatch against
    ;; the official catalog.
    (define catalogs
      (list "../../share/racket/self-catalog"
            (release-catalog-url version)
            #f))
    (call-with-output-file dest
      #:exists 'truncate/replace
      (lambda (out)
        (write `#hash((catalogs . ,catalogs)
                      (gui-interactive-file . racket/gui/interactive)
                      (installation-name . ,version)
                      (pkg-catalog-lookup-version . ,(catalog-lookup-version version))
                      (interactive-file . racket/interactive/tstring))
               out)
        (newline out)
      ) ; end lambda out
    ) ; end call-with-output-file
  ) ; end begin write-brew-config!
) ; end define write-brew-config!

(define (skip-brew-source-path? rel)
  (begin
    (define elems (map path->string (explode-path rel)))
    (define base (if (null? elems) "" (last elems)))
    (or (for/or ([elem (in-list elems)])
          (member elem '(".git" ".hg" ".svn" ".github" "compiled"))
        ) ; end for/or ignored path element
        (member base '(".gitattributes" ".gitignore"))
        (string-prefix? base ".LOCK")
        (member base '(".DS_Store" "_zuo.db" "_zuo_tc.db"))
        (regexp-match? #rx"[.]zo$" base)
        (regexp-match? #rx"[.]dep$" base)
        (regexp-match? #rx"[.]bak$" base)
        (regexp-match? #rx"[.]orig$" base)
        (regexp-match? #rx"[.]rej$" base)
        (regexp-match? #rx"~$" base))
  ) ; end begin skip-brew-source-path?
) ; end define skip-brew-source-path?

(define (copy-brew-tree! src dest #:skip-first-components [skip-first-components '()])
  (begin
    (assert-directory 'copy-brew-tree! src)
    (when (directory-exists? dest)
      (delete-directory/files dest)
    ) ; end when old dest exists
    (make-directory* dest)
    (define src/ (path->directory-path src))
    (for ([path (in-list (sort (find-files (lambda (_) #t) src)
                               path<?
                               #:key (lambda (p) (find-relative-path src/ p))))])
      (unless (equal? (simplify-path path) (simplify-path src))
        (define rel (find-relative-path src/ path))
        (define rel-elems (map path->string (explode-path rel)))
        (unless (or (skip-brew-source-path? rel)
                    (and (pair? rel-elems)
                         (member (car rel-elems) skip-first-components)))
          (define target (build-path dest rel))
          (cond
            [(directory-exists? path)
             (make-directory* target)
             (file-or-directory-permissions target (file-or-directory-permissions path 'bits))]
            [(file-exists? path)
             (make-directory* (path-only target))
             (copy-file path target #t)
             (file-or-directory-permissions target (file-or-directory-permissions path 'bits))]
            [(link-exists? path)
             (make-directory* (path-only target))
             (copy-file path target #t)]
          ) ; end cond source path kind
        ) ; end unless skipped path
      ) ; end unless root path
    ) ; end for source path
  ) ; end begin copy-brew-tree!
) ; end define copy-brew-tree!

(define brew-source-pruned-source-dirs
  '(("ChezScheme" "csug")
    ("ChezScheme" "release_notes")
    ("ChezScheme" "nanopass" "doc")
    ("ChezScheme" "stex" "doc")
    ("ChezScheme" "mats")
    ("ChezScheme" "examples")))

(define (replace-exact-source! who path old new)
  (begin
    (assert-file who path)
    (define content (file->string path))
    (define old-rx (regexp (regexp-quote old)))
    (define count (regexp-match-count old-rx content))
    (unless (= count 1)
      (raise-user-error who "~a"
                        f"expected exactly one source patch match in {(clean-path-string path)}, found {count}")
    ) ; end unless exactly one match
    (write-text-file! path (regexp-replace old-rx content new))
  ) ; end begin replace-exact-source!
) ; end define replace-exact-source!

(define (patch-brew-chez-minimal-build! src-dir)
  (begin
    (define chez-dir (build-path src-dir "ChezScheme"))
    (replace-exact-source!
     'patch-brew-chez-minimal-build!
     (build-path chez-dir "build.zuo")
     "  (define bounce-dirs
    '(\"c\" \"s\" \"mats\" \"examples\"))"
     "  (define bounce-dirs
    '(\"c\" \"s\"))")
    (replace-exact-source!
     'patch-brew-chez-minimal-build!
     (build-path chez-dir "build.zuo")
     "  (define (cross-build-boot/safe+examples token args)
    (cross-build-boot token args (hash 'o \"2\" 'd \"3\" 'i \"t\") '(\"all\" \"examples\") #t))"
     "  (define (cross-build-boot/safe+examples token args)
    (cross-build-boot token args (hash 'o \"2\" 'd \"3\" 'i \"t\") '(\"all\") #t))")
    (replace-exact-source!
     'patch-brew-chez-minimal-build!
     (build-path chez-dir "s" "build.zuo")
     "(require \"../makefiles/lib.zuo\"
         \"machine.zuo\"
         (only-in \"../examples/build.zuo\"
                  [targets-at examples-targets-at]))"
     "(require \"../makefiles/lib.zuo\"
         \"machine.zuo\")")
    (replace-exact-source!
     'patch-brew-chez-minimal-build!
     (build-path chez-dir "s" "build.zuo")
     "       [:target examples ()
                ,(lambda (token)
                   (mkdir-p (at-dir \"../examples\"))
                   (build (find-target \"all\" (examples-targets-at (make-at-dir (at-dir \"../examples\")) vars))
                          token))]"
     "       [:target examples ()
                ,(lambda (token)
                   (error \"examples target is not included in the minimal source archive\"))]")
    (replace-exact-source!
     'patch-brew-chez-minimal-build!
     (build-path chez-dir "makefiles" "install.zuo")
     "    (apply I (list* \"-m\" \"444\" (append
                                (map (lambda (n) (at-source* \"../examples\" n))
                                     (ls (at-source \"../examples\")))
                                (list LibExamples)))))"
     "    (when (directory-exists? (at-source \"../examples\"))
      (apply I (list* \"-m\" \"444\" (append
                                  (map (lambda (n) (at-source* \"../examples\" n))
                                       (ls (at-source \"../examples\")))
                                  (list LibExamples))))))")
    (replace-exact-source!
     'patch-brew-chez-minimal-build!
     (build-path chez-dir "makefiles" "bintar.zuo")
     "  (immediate \"examples\")"
     "  (when (directory-exists? (at-source \"../examples\"))
    (immediate \"examples\"))")
  ) ; end begin patch-brew-chez-minimal-build!
) ; end define patch-brew-chez-minimal-build!

(define (prune-brew-source-assets! src-dir)
  (begin
    (for ([rel (in-list brew-source-pruned-source-dirs)])
      (define dir (apply build-path src-dir rel))
      (when (directory-exists? dir)
        (delete-directory/files dir))
    ) ; end for pruned source dir
  ) ; end begin prune-brew-source-assets!
) ; end define prune-brew-source-assets!

(define (brew-package-source racket-root name)
  (or (for/or ([candidate (in-list (list (build-path racket-root "pkgs" name)
                                         (build-path racket-root "racket" "share" "pkgs" name)))])
        (and (directory-exists? candidate) candidate)
      ) ; end for/or candidates
      (raise-user-error 'brew-package-source "~a"
                        f"cannot find package {name} in {(clean-path-string racket-root)}/pkgs or {(clean-path-string racket-root)}/racket/share/pkgs")))

(define (datum->source v)
  (call-with-output-string (lambda (out) (write v out))))

(define (brew-package-link-name name)
  (begin
    (define pair (assoc name brew-package-links))
    (unless pair
      (raise-user-error 'brew-package-link-name "~a"
                        f"package has no explicit collection link mapping: {name}")
    ) ; end unless known package link
    (cdr pair)
  ) ; end begin brew-package-link-name
) ; end define brew-package-link-name

(define (write-brew-links! dest packages)
  (begin
    (define entries
      (for/list ([name (in-list packages)])
        (define link-name (brew-package-link-name name))
        (cond
          [(eq? link-name 'root)
           `(root (#"pkgs" ,(string->bytes/utf-8 name)))]
          [else
           `(,link-name (#"pkgs" ,(string->bytes/utf-8 name)))]
        ) ; end cond link entry
      ) ; end for/list entries
    ) ; end define entries
    (call-with-output-file dest
      #:exists 'truncate/replace
      (lambda (out)
        (write entries out)
        (newline out)
      ) ; end lambda out
    ) ; end call-with-output-file
  ) ; end begin write-brew-links!
) ; end define write-brew-links!

(define (brew-sc-pkg? name)
  (member name '("racket-tstring" "tstring")))

(define (brew-auto-pkg? name)
  (not (member name '("racket-lib" "tstring"))))

(define (brew-pkg-info-value name checksum)
  (begin
    (define auto? (brew-auto-pkg? name))
    (cond
      [(brew-sc-pkg? name)
       f"#s((sc-pkg-info pkg-info 3) (catalog {(datum->source name)}) {(datum->source checksum)} {(if auto? "#t" "#f")} {(datum->source name)})"]
      [else
       f"#s(pkg-info (catalog {(datum->source name)}) {(datum->source checksum)} {(if auto? "#t" "#f")})"]
    ) ; end cond pkg info kind
  ) ; end begin brew-pkg-info-value
) ; end define brew-pkg-info-value

(define (write-brew-pkgs-db! dest packages checksums)
  (begin
    (define entries
      (for/hash ([name (in-list packages)])
        (define checksum
          (hash-ref checksums name
                    (lambda ()
                      (raise-user-error 'write-brew-pkgs-db! "~a"
                                        f"package has no self-catalog checksum: {name}"))))
        (values name (brew-pkg-info-value name checksum))
      ) ; end for/hash entries
    ) ; end define entries
    (call-with-output-file dest
      #:exists 'truncate/replace
      (lambda (out)
        (display "#hash(" out)
        (for ([name (in-list (sort packages string<?))]
              [idx (in-naturals)])
          (unless (zero? idx)
            (display " " out)
          ) ; end unless first entry
          (display "(" out)
          (write name out)
          (display " . " out)
          (display (hash-ref entries name) out)
          (display ")" out)
        ) ; end for package entry
        (display ")\n" out)
      ) ; end lambda out
    ) ; end call-with-output-file
  ) ; end begin write-brew-pkgs-db!
) ; end define write-brew-pkgs-db!

(define (brew-self-catalog-dir dist-root)
  (build-path dist-root "share" "self-catalog"))

(define (write-brew-package-archive! pkg-dir archive-path)
  (begin
    (parameterize ([current-directory pkg-dir])
      (call-with-output-file archive-path
        #:exists 'truncate/replace
        (lambda (out)
          (tar->output (relative-files-from pkg-dir pkg-dir)
                       out
                       #:timestamp 0
                       #:format 'pax)
        ) ; end lambda archive out
      ) ; end call-with-output-file archive
    ) ; end parameterize package dir
    (call-with-input-file archive-path sha1)
  ) ; end begin write-brew-package-archive!
) ; end define write-brew-package-archive!

(define (brew-package-catalog-metadata pkgs-dir name)
  (begin
    (define info (get-info/full (build-path pkgs-dir name)))
    (unless info
      (raise-user-error 'brew-package-catalog-metadata "~a"
                        f"package has no readable info.rkt: {name}")
    ) ; end unless readable info
    (values (info 'deps (lambda () '()))
            (info 'pkg-desc (lambda () f"{name} (part of the Racket distribution)")))
  ) ; end begin brew-package-catalog-metadata
) ; end define brew-package-catalog-metadata

(define (write-brew-catalog-entry! catalog-pkg-dir pkgs-dir name checksum)
  (begin
    (define-values (deps desc) (brew-package-catalog-metadata pkgs-dir name))
    ;; relative to the catalog root directory, like the entries that
    ;; `pkg/dirs-catalog` writes for the in-tree pkgs-catalog
    (define source f"pkgs/{name}.tar")
    (call-with-output-file (build-path catalog-pkg-dir name)
      #:exists 'truncate/replace
      (lambda (out)
        (display "#hash((author . \"\")" out)
        (display f" (checksum . {(datum->source checksum)})" out)
        (display f" (dependencies . {(datum->source deps)})" out)
        (display f" (description . {(datum->source desc)})" out)
        (display " (modules . ())" out)
        (display f" (name . {(datum->source name)})" out)
        (display f" (source . {(datum->source source)})" out)
        (display " (tags . ()))\n" out)
      ) ; end lambda entry out
    ) ; end call-with-output-file entry
  ) ; end begin write-brew-catalog-entry!
) ; end define write-brew-catalog-entry!

;; Builds share/self-catalog inside the staged tree: one deterministic
;; .tar archive per shipped package plus a file-catalog entry that
;; records the archive's SHA-1, and returns the package->checksum map so
;; pkgs.rktd can record the same values. With this catalog configured
;; ahead of the release catalogs, `raco pkg` update checks compare the
;; recorded checksum against this catalog and correctly report the
;; shipped packages as up to date.
(define (write-brew-self-catalog! dist-root packages)
  (begin
    (define pkgs-dir (build-path dist-root "share" "pkgs"))
    (define catalog-dir (brew-self-catalog-dir dist-root))
    (define catalog-pkg-dir (build-path catalog-dir "pkg"))
    (define catalog-archives-dir (build-path catalog-dir "pkgs"))
    (make-directory* catalog-pkg-dir)
    (make-directory* catalog-archives-dir)
    (for/hash ([name (in-list (sort packages string<?))])
      (define checksum
        (write-brew-package-archive! (build-path pkgs-dir name)
                                     (build-path catalog-archives-dir f"{name}.tar")))
      (write-brew-catalog-entry! catalog-pkg-dir pkgs-dir name checksum)
      (values name checksum)
    ) ; end for/hash package archives
  ) ; end begin write-brew-self-catalog!
) ; end define write-brew-self-catalog!

(define (patch-brew-racket-lib-info! pkgs-dir)
  (begin
    (define info-path (build-path pkgs-dir "racket-lib" "info.rkt"))
    (assert-file 'patch-brew-racket-lib-info! info-path)
    (define content (file->string info-path))
    (define excluded-dependency-line-rx
      (regexp (regexp-quote brew-racket-lib-excluded-dependency-line)))
    (define dependency-count
      (regexp-match-count excluded-dependency-line-rx content))
    (unless (= dependency-count 1)
      (raise-user-error 'patch-brew-racket-lib-info! "~a"
                        f"expected exactly one excluded platform dependency in {(clean-path-string info-path)}, found {dependency-count}")
    ) ; end unless exactly one excluded dependency
    (define patched-content
      (regexp-replace excluded-dependency-line-rx content ""))
    (when (string-contains? patched-content brew-racket-lib-excluded-dependency)
      (raise-user-error 'patch-brew-racket-lib-info! "~a"
                        f"excluded platform dependency still present after patch: {(clean-path-string info-path)}")
    ) ; end when dependency still present
    (write-text-file! info-path patched-content)
  ) ; end begin patch-brew-racket-lib-info!
) ; end define patch-brew-racket-lib-info!

(define (remove-exact-dependency! who info-path content dependency)
  (begin
    (define dependency-rx (regexp (regexp-quote dependency)))
    (define dependency-count (regexp-match-count dependency-rx content))
    (unless (= dependency-count 1)
      (raise-user-error who "~a"
                        f"expected exactly one excluded platform dependency in {(clean-path-string info-path)}, found {dependency-count}: {dependency}")
    ) ; end unless exactly one dependency
    (regexp-replace dependency-rx content "")
  ) ; end begin remove-exact-dependency!
) ; end define remove-exact-dependency!

(define (patch-brew-draw-lib-info! pkgs-dir)
  (begin
    (define info-path (build-path pkgs-dir "draw-lib" "info.rkt"))
    (assert-file 'patch-brew-draw-lib-info! info-path)
    (define patched-content
      (for/fold ([content (file->string info-path)])
                ([dependency (in-list brew-draw-lib-excluded-dependencies)])
        (remove-exact-dependency! 'patch-brew-draw-lib-info!
                                  info-path
                                  content
                                  dependency)
      ) ; end for/fold remove dependencies
    ) ; end define patched-content
    (for ([dependency (in-list brew-draw-lib-excluded-dependencies)])
      (when (string-contains? patched-content dependency)
        (raise-user-error 'patch-brew-draw-lib-info! "~a"
                          f"excluded platform dependency still present after patch: {(clean-path-string info-path)}")
      ) ; end when dependency still present
    ) ; end for dependency check
    (write-text-file! info-path patched-content)
  ) ; end begin patch-brew-draw-lib-info!
) ; end define patch-brew-draw-lib-info!

(define (copy-brew-licenses! racket-root dest-share)
  (begin
    (for ([name (in-list '("LICENSE-APACHE.txt"
                          "LICENSE-GPL.txt"
                          "LICENSE-LGPL.txt"
                          "LICENSE-MIT.txt"
                          "LICENSE-libscheme.txt"
                          "LICENSE.txt"))])
      (define share-src (build-path racket-root "racket" "share" name))
      (define src-src (build-path racket-root "racket" "src" name))
      (define src
        (cond
          [(file-exists? share-src) share-src]
          [(file-exists? src-src) src-src]
          [else
           (raise-user-error 'copy-brew-licenses! "~a" f"missing license file: {name}")]
        ) ; end cond license source
      ) ; end define src
      (copy-file src (build-path dest-share name) #t)
    ) ; end for license
  ) ; end begin copy-brew-licenses!
) ; end define copy-brew-licenses!

(define brew-required-pb-files
  '("src/ChezScheme/boot/pb/petite.boot"
    "src/ChezScheme/boot/pb/scheme.boot"
    "src/ChezScheme/boot/pb/equates.h"
    "src/ChezScheme/boot/pb/scheme.h"))

;; The pb boot files are not tracked by the Racket repository: `make
;; pb-fetch` clones them from racket/pb into racket/src/ChezScheme/boot/pb.
;; A checkout without them yields an archive that no consumer can
;; bootstrap (release-9.3.12 run 40859205315: deb, rpm, Windows and the
;; bottle build all stopped at configure), so the brew target refuses to
;; stage such a tree.
(define (assert-brew-pb-boot-files! c)
  (for ([relative-path (in-list brew-required-pb-files)])
    (define path (build-path (cfg-racket-root c) "racket" relative-path))
    (unless (file-exists? path)
      (raise-user-error 'brew "~a"
                        f"racket-root has no pb boot files (run `make pb-fetch` in the Racket checkout): missing {(clean-path-string path)}")
    ) ; end unless pb file present
  ) ; end for required pb files
) ; end define assert-brew-pb-boot-files!

(define (stage-brew-source! c packages)
  (begin
    (assert-brew-pb-boot-files! c)
    (define stage-root (brew-source-stage-root c))
    (define dist-root (brew-source-dist-root c))
    (reset-managed-dir! 'stage-brew-source! stage-root)
    (make-directory* dist-root)
    (write-brew-source-readme! (build-path dist-root "README") (cfg-source-version c))
    (make-directory* (build-path dist-root "etc"))
    (write-brew-config! (build-path dist-root "etc" "config.rktd") (cfg-source-version c))
    (copy-brew-tree! (build-path (cfg-racket-root c) "racket" "collects")
                     (build-path dist-root "collects"))
    (define staged-src (build-path dist-root "src"))
    (copy-brew-tree! (build-path (cfg-racket-root c) "racket" "src")
                     staged-src
                     #:skip-first-components '("build"))
    (patch-brew-chez-minimal-build! staged-src)
    (prune-brew-source-assets! staged-src)
    (define share-dir (build-path dist-root "share"))
    (define pkgs-dir (build-path share-dir "pkgs"))
    (make-directory* pkgs-dir)
    (copy-brew-licenses! (cfg-racket-root c) share-dir)
    (write-brew-links! (build-path share-dir "links.rktd") packages)
    (for ([name (in-list packages)])
      (copy-brew-tree! (brew-package-source (cfg-racket-root c) name)
                       (build-path pkgs-dir name))
    ) ; end for package copy
    (patch-brew-racket-lib-info! pkgs-dir)
    (when (cfg-with-docs? c)
      (patch-brew-draw-lib-info! pkgs-dir)
    ) ; end when docs require draw-lib metadata patch
    ;; the archives must be built from the staged (already patched)
    ;; package trees, and pkgs.rktd must record the same checksums that
    ;; the self catalog advertises
    (define checksums (write-brew-self-catalog! dist-root packages))
    (write-brew-pkgs-db! (build-path pkgs-dir "pkgs.rktd") packages checksums)
    dist-root
  ) ; end begin stage-brew-source!
) ; end define stage-brew-source!

(define (relative-files-from base root)
  (begin
    (define base/ (path->directory-path base))
    (sort
     (for/list ([p (in-list (find-files file-exists? root))])
       (find-relative-path base/ p)
     ) ; end for/list relative files
     path<?)
  ) ; end begin relative-files-from
) ; end define relative-files-from

(define (make-brew-tgz! c dist-root)
  (begin
    (define tgz-path (brew-output-tgz c))
    (define parent (path-only dist-root))
    (define tar-path (path-replace-extension tgz-path #".tar"))
    (assert-executable 'make-brew-tgz! "gzip")
    (make-directory* (cfg-artifact-dir c))
    (when (file-exists? tar-path)
      (delete-file tar-path)
    ) ; end when old tar exists
    (when (file-exists? tgz-path)
      (delete-file tgz-path)
    ) ; end when old tgz exists
    (parameterize ([current-directory parent])
      (call-with-output-file tar-path
        #:exists 'truncate/replace
        (lambda (out)
          (tar->output (relative-files-from parent (file-name-from-path dist-root))
                       out
                       #:timestamp 0
                       #:format 'pax)
        ) ; end lambda tar out
      ) ; end call-with-output-file tar
    ) ; end parameterize parent dir
    (define gzip (resolve-executable 'make-brew-tgz! "gzip"))
    (define-values (proc out in err)
      (subprocess #f #f #f gzip "-n" "-c" (clean-path-string tar-path))
    ) ; end define-values gzip process
    (close-output-port in)
    (call-with-output-file tgz-path
      #:exists 'truncate/replace
      (lambda (tgz-out)
        (copy-port out tgz-out)
      ) ; end lambda tgz out
    ) ; end call-with-output-file tgz
    (define stderr (port->string err))
    (subprocess-wait proc)
    (define status (subprocess-status proc))
    (close-input-port out)
    (close-input-port err)
    (delete-file tar-path)
    (unless (zero? status)
      (raise-user-error 'make-brew-tgz! "~a" f"gzip failed with exit {status}: {stderr}")
    ) ; end unless gzip success
    tgz-path
  ) ; end begin make-brew-tgz!
) ; end define make-brew-tgz!

(define (brew-tgz-member-path c relative-path)
  f"racket-{(cfg-source-version c)}/{relative-path}")

(define (brew-tgz-file-content c relative-path)
  (capture! 'validate-brew-tgz!
            (cfg-tar-bin c)
            (list "-xOf"
                  (clean-path-string (brew-output-tgz c))
                  (brew-tgz-member-path c relative-path))))

(define (validate-brew-tgz-file! c relative-path)
  (begin
    (brew-tgz-file-content c relative-path)
    (void)
  ) ; end begin validate-brew-tgz-file!
) ; end define validate-brew-tgz-file!

(define (validate-brew-tgz-content! c)
  (begin
    (assert-executable 'validate-brew-tgz! (cfg-tar-bin c))
    (for ([relative-path (in-list (brew-required-package-files c))])
      (validate-brew-tgz-file! c relative-path)
    ) ; end for required package files
    (for ([relative-path (in-list brew-required-pb-files)])
      (validate-brew-tgz-file! c relative-path)
    ) ; end for required pb boot files
    (define links-content (brew-tgz-file-content c "share/links.rktd"))
    (for ([needle (in-list (brew-required-link-needles c))])
      (unless (string-contains? links-content needle)
        (raise-user-error 'validate-brew-tgz! "~a"
                          f"brew source tgz links.rktd is missing: {needle}")
      ) ; end unless link needle
    ) ; end for required links
    (define pkgs-db-content (brew-tgz-file-content c "share/pkgs/pkgs.rktd"))
    (for ([needle (in-list (brew-required-pkgs-db-needles c))])
      (unless (string-contains? pkgs-db-content needle)
        (raise-user-error 'validate-brew-tgz! "~a"
                          f"brew source tgz pkgs.rktd is missing: {needle}")
      ) ; end unless pkgs db needle
    ) ; end for required pkgs db entries
    (define pkgs-db (read (open-input-string pkgs-db-content)))
    (define tgz-members
      (capture! 'validate-brew-tgz!
                (cfg-tar-bin c)
                (list "-tf" (clean-path-string (brew-output-tgz c)))))
    (for ([name (in-list (brew-source-packages c))])
      (define entry-content (brew-tgz-file-content c f"share/self-catalog/pkg/{name}"))
      (define entry (read (open-input-string entry-content)))
      (define catalog-checksum (hash-ref entry 'checksum ""))
      (unless (regexp-match? #px"^[0-9a-f]{40}$" catalog-checksum)
        (raise-user-error 'validate-brew-tgz! "~a"
                          f"self catalog entry has no usable checksum: {name}")
      ) ; end unless checksum shape
      (define db-info (hash-ref pkgs-db name #f))
      (define db-checksum (and db-info (vector-ref (struct->vector db-info) 2)))
      (unless (equal? catalog-checksum db-checksum)
        (raise-user-error 'validate-brew-tgz! "~a"
                          f"self catalog and pkgs.rktd checksums disagree for: {name}")
      ) ; end unless checksums agree
      (unless (string-contains? tgz-members
                                (brew-tgz-member-path c f"share/self-catalog/pkgs/{name}.tar"))
        (raise-user-error 'validate-brew-tgz! "~a"
                          f"brew source tgz is missing the self catalog archive for: {name}")
      ) ; end unless archive member present
    ) ; end for self catalog entries
    (define racket-lib-info-content
      (brew-tgz-file-content c "share/pkgs/racket-lib/info.rkt"))
    (when (string-contains? racket-lib-info-content brew-racket-lib-excluded-dependency)
      (raise-user-error 'validate-brew-tgz! "~a"
                        f"brew source tgz racket-lib/info.rkt still depends on excluded package: {brew-racket-lib-excluded-dependency}")
    ) ; end when excluded dependency still present
    (when (cfg-with-docs? c)
      (define draw-lib-info-content
        (brew-tgz-file-content c "share/pkgs/draw-lib/info.rkt"))
      (for ([dependency (in-list brew-draw-lib-excluded-dependencies)])
        (when (string-contains? draw-lib-info-content dependency)
          (raise-user-error 'validate-brew-tgz! "~a"
                            f"brew source tgz draw-lib/info.rkt still depends on excluded package: {dependency}")
        ) ; end when excluded draw dependency still present
      ) ; end for excluded draw dependency
    ) ; end when docs enabled
  ) ; end begin validate-brew-tgz-content!
) ; end define validate-brew-tgz-content!

(define (formula-mode-incremental? c)
  (string=? (cfg-formula-build-mode c) "incremental"))

(define (formula-mode-full? c)
  (string=? (cfg-formula-build-mode c) "full"))

(define (default-source-tag who source-version)
  (begin
    (when (string=? source-version "unknown")
      (raise-user-error who "release tag must be configured when Racket source version is unknown")
    ) ; end when source version unknown
    f"v{source-version}"
  ) ; end begin default-source-tag
) ; end define default-source-tag

(define (release-tag-from-config-or-source-version who config-path tag-key source-version)
  (begin
    (define fallback (lambda () (default-source-tag who source-version)))
    (cond
      [(file-exists? config-path)
       (define raw (read-rktd-hash who config-path))
       (define value (hash-ref raw tag-key #f))
       (cond
         [(not value) (fallback)]
         [(and (string? value) (not (string=? value ""))) value]
         [else (raise-user-error who "~a" f"config key must be a non-empty string: {tag-key}")]
       ) ; end cond configured tag
      ]
      [else
       (fallback)]
    ) ; end cond config exists
  ) ; end begin release-tag-from-config-or-source-version
) ; end define release-tag-from-config-or-source-version

(define (formula-source-tag c)
  (release-tag-from-config-or-source-version
   'formula-source-url
   (cfg-source-release-config c)
   'source-release-tag
   (cfg-source-version c)))

(define (source-release-default-tag c)
  (release-tag-from-config-or-source-version
   'source-release-config
   (cfg-source-release-config c)
   'source-release-tag
   (cfg-source-version c)))

(define (apt-release-default-tag c)
  (release-tag-from-config-or-source-version
   'apt-release-config
   (cfg-apt-release-config c)
   'apt-release-tag
   (cfg-source-version c)))

(define (github-release-tag-from-root-url who root-url)
  (match (regexp-match #rx"^https://github[.]com/[^/]+/[^/]+/releases/download/([^/]+)$" root-url)
    [(list _ tag) tag]
    [_ (raise-user-error who "~a"
                         f"--bottle-root-url must be a GitHub release download URL: {root-url}")]
  ) ; end match github release root url
) ; end define github-release-tag-from-root-url

(define (assert-homebrew-tap! c)
  (begin
    (assert-directory 'assert-homebrew-tap! (cfg-homebrew-tap c))
    (assert-directory 'assert-homebrew-tap! (build-path (cfg-homebrew-tap c) ".git"))
    (assert-directory 'assert-homebrew-tap! (build-path (cfg-homebrew-tap c) "Formula"))
    (when (cfg-update-formula? c)
      (when (formula-mode-incremental? c)
        (assert-file 'assert-homebrew-tap! (cfg-formula c))
      ) ; end when incremental formula requires existing file
      (unless (path-contained-in? (cfg-formula c) (build-path (cfg-homebrew-tap c) "Formula"))
        (raise-user-error 'assert-homebrew-tap! "~a"
                          f"formula must be inside tap Formula directory: {(clean-path-string (cfg-formula c))}")
      ) ; end unless formula inside tap Formula
      (unless (equal? (file-name-from-path (cfg-formula c)) (string->path "racket@9.rb"))
        (raise-user-error 'assert-homebrew-tap! "~a"
                          f"formula file must be racket@9.rb: {(clean-path-string (cfg-formula c))}")
      ) ; end unless formula basename expected
    ) ; end when update formula
  ) ; end begin assert-homebrew-tap!
) ; end define assert-homebrew-tap!

(define (formula-source-url c)
  f"https://github.com/CutieDeng/racket/releases/download/{(formula-source-tag c)}/{(brew-source-tgz-name c)}")

(define (formula-root-url c)
  f"root_url \"{(cfg-bottle-root-url c)}\"")

(define (formula-root-url-line c)
  f"    {(formula-root-url c)}")

(define (formula-source-url-line c)
  f"  url \"{(formula-source-url c)}\"")

(define (formula-source-sha256-line digest)
  f"  sha256 \"{digest}\"")

(define (formula-version-line c)
  f"  version \"{(cfg-formula-version c)}\"")

(define (formula-docs-test-content rb-bin)
  f"
    output = shell_output(\"{rb-bin}/raco docs --help\")
    assert_match \"search-terms\", output

    output = shell_output(\"{rb-bin}/raco doc --help\")
    assert_match \"search-terms\", output
")

(define (formula-sha256 formula-path)
  (begin
    (define content (file->string formula-path))
    (match (regexp-match #px"(?m:^  sha256 \"([0-9a-f]{64})\")" content)
      [(list _ digest) digest]
      [_ (raise-user-error 'formula-sha256 "~a"
                           f"formula has no source sha256 line: {(clean-path-string formula-path)}")]
    ) ; end match formula sha
  ) ; end begin formula-sha256
) ; end define formula-sha256

;; formulae before pkg-9.3.34.3 kept the Racket config in HOMEBREW_PREFIX/etc;
;; incremental mode rewrites these strings and the validator rejects them
(define brew-etc-config-strings
  (list "--sysconfdir=#{etc}"
        "etc/\"racket/config.rktd\""))
(define brew-keg-config-strings
  (list "--sysconfdir=#{libexec}"
        "libexec/\"racket/config.rktd\""))

(define (validate-formula-file! c formula-path)
  (begin
    (assert-nonempty-file 'validate-formula-file! formula-path)
    (define content (file->string formula-path))
    (for ([needle (in-list (list "class RacketAT9 < Formula"
                                 generated-code-notice-marker
                                 f"url \"{(formula-source-url c)}\""
                                 f"version \"{(cfg-formula-version c)}\""
	                                 "on_intel do\n    depends_on \"openssl@3\"\n  end"
		                                 "depends_on \"ncurses\""
		                                 "racket_config.atomic_write content"
		                                 "(compiled-file-system-cache-root . \\\"#{system_cache_root}\\\")"
		                                 "content.sub!(/\\)\\s*\\z/"
				                                 ;; incremental mode keeps the helper methods; full
				                                 ;; mode inlines them (Homebrew/SingleUseMethod)
				                                 '("setup_system_cache" "system_cache_root.mkpath")
				                                 "with_setup_bootstrap_config"
				                                 "could not prepare Racket setup bootstrap config"
			                                 '("preserve_compiled_cache_dir?" "preserved_root = system_cache_root.cleanpath")
			                                 "next if dir.end_with?(\"/info-domain/compiled\")"
			                                 '("system_cache_populated?" "system compiled cache is empty")
			                                 "prefix/\"var/cache/racket/compiled#{share}/racket/collects\""
					                                 "system bin/\"racket\", \"-U\", \"-G\", config_dir.to_s, \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",\n             \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\", \"--no-launcher\""
	                                 "test do"
	                                 f"assert_match \"{(cfg-source-version c)}\""))])
      ;; a needle is a string, or a list of alternatives of which one must occur
      (define alternatives (if (string? needle) (list needle) needle))
      (unless (for/or ([alt (in-list alternatives)]) (string-contains? content alt))
        (raise-user-error 'validate-formula-file! "~a"
                          f"formula is missing expected content: {(string-join alternatives " | ")}")
      ) ; end unless needle present
    ) ; end for formula needle
    ;; HOMEBREW_PREFIX/etc survives upgrades with the old version's paths,
    ;; so the config must stay in the keg
    (for ([stale (in-list brew-etc-config-strings)])
      (when (string-contains? content stale)
        (raise-user-error 'validate-formula-file! "~a"
                          f"formula keeps the Racket config in HOMEBREW_PREFIX/etc ({stale}): {(clean-path-string formula-path)}")
      ) ; end when stale etc config
    ) ; end for stale etc config
    (when (cfg-with-docs? c)
      (for ([needle (in-list (list "raco docs --help"
                                   "raco doc --help"))])
        (unless (string-contains? content needle)
          (raise-user-error 'validate-formula-file! "~a"
                            f"formula with --within-docs is missing expected content: {needle}")
        ) ; end unless docs needle present
      ) ; end for docs formula needle
    ) ; end when docs enabled
    (unless (= 1 (regexp-match-count #px"(?m:^  sha256 \"[0-9a-f]{64}\")" content))
      (raise-user-error 'validate-formula-file! "~a"
                        f"formula must contain exactly one source sha256 line: {(clean-path-string formula-path)}")
    ) ; end unless one source sha
    (unless (= 1 (regexp-match-count #px"(?m:^  version \"[^\"]+\")" content))
      (raise-user-error 'validate-formula-file! "~a"
                        f"formula must contain exactly one version line: {(clean-path-string formula-path)}")
    ) ; end unless one formula version
    (validate-formula-version-before-sha! 'validate-formula-file! content formula-path)
	    (when (> (regexp-match-count #px"(?m:^    root_url \"[^\"]+\")" content) 1)
	      (raise-user-error 'validate-formula-file! "~a"
	                        f"formula must contain at most one bottle root_url line: {(clean-path-string formula-path)}")
	    ) ; end when too many root_url lines
	    (when (string-contains? content "end, \"--no-launcher\"")
	      (raise-user-error 'validate-formula-file! "~a"
	                        f"formula has stale no-launcher text after a Ruby block: {(clean-path-string formula-path)}")
	    ) ; end when stale no-launcher text
	    (formula-sha256 formula-path)
    (void)
  ) ; end begin validate-formula-file!
) ; end define validate-formula-file!

(define (validate-formula-template! formula-path)
  (begin
    (assert-nonempty-file 'validate-formula-template! formula-path)
    (define content (file->string formula-path))
    (for ([needle (in-list (list "class RacketAT9 < Formula"
                                 generated-code-notice-marker
                                 "racket-minimal-"
                                 "test do"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-formula-template! "~a"
                          f"formula template is missing expected content: {needle}")
      ) ; end unless needle present
    ) ; end for template needle
    (unless (= 1 (regexp-match-count #px"(?m:^  url \"[^\"]+racket-minimal-[^\"]+-src[.]tgz\")" content))
      (raise-user-error 'validate-formula-template! "~a"
                        f"formula template must contain exactly one source url line: {(clean-path-string formula-path)}")
    ) ; end unless one source url
    (unless (= 1 (regexp-match-count #px"(?m:^  sha256 \"[0-9a-f]{64}\")" content))
      (raise-user-error 'validate-formula-template! "~a"
                        f"formula template must contain exactly one source sha256 line: {(clean-path-string formula-path)}")
    ) ; end unless one source sha
    (when (> (regexp-match-count #px"(?m:^  version \"[^\"]+\")" content) 1)
      (raise-user-error 'validate-formula-template! "~a"
                        f"formula template must contain at most one version line: {(clean-path-string formula-path)}")
    ) ; end when too many formula versions
    (validate-formula-version-before-sha! 'validate-formula-template! content formula-path)
    (when (> (regexp-match-count #px"(?m:^    root_url \"[^\"]+\")" content) 1)
      (raise-user-error 'validate-formula-template! "~a"
                        f"formula template must contain at most one bottle root_url line: {(clean-path-string formula-path)}")
    ) ; end when too many root_url lines
  ) ; end begin validate-formula-template!
) ; end define validate-formula-template!

(define (set-formula-bottle-root-url! c formula-path)
  (begin
    (assert-nonempty-file 'set-formula-bottle-root-url! formula-path)
    (define content (file->string formula-path))
    (define root-url-rx #px"(?m:^    root_url \"[^\"]+\")")
    (define root-url-count (regexp-match-count root-url-rx content))
    (cond
      [(= root-url-count 0)
       (validate-formula-file! c formula-path)]
      [(= root-url-count 1)
       (write-text-file! formula-path (regexp-replace root-url-rx content (formula-root-url-line c)))
       (validate-formula-file! c formula-path)]
      [else
       (raise-user-error 'set-formula-bottle-root-url! "~a"
                         f"formula must contain at most one bottle root_url line: {(clean-path-string formula-path)}")]
    ) ; end cond root_url count
  ) ; end begin set-formula-bottle-root-url!
) ; end define set-formula-bottle-root-url!

(define brew-configure-racket-method
"  def configure_racket
    config_entries = [
      \"(default-scope . \\\"installation\\\")\",
      \"(compiled-file-cache-roots . (user system))\",
      \"(compiled-file-system-cache-root . \\\"#{system_cache_root}\\\")\",
    ].join(\" \")
    content = racket_config.read
    %w[
      default-scope
      compiled-file-cache-roots
      compiled-file-system-cache-root
    ].each do |key|
      content = content.gsub(/\\s*\\(#{Regexp.escape(key)}\\s+\\.\\s+(?:\"[^\"]*\"|\\([^)]*\\)|[^\\s)]*)\\)/, \"\")
    end
    raise \"could not append Racket config entries\" unless content.sub!(/\\)\\s*\\z/, \" #{config_entries})\\n\")

    racket_config.atomic_write content
  end")

(define brew-setup-bootstrap-config-method
"  def with_setup_bootstrap_config
    require \"tmpdir\"

    Dir.mktmpdir(\"racket-setup-bootstrap-config\") do |dir|
      config_dir = Pathname(dir)
      content = racket_config.read.gsub(/\\s*\\(compiled-file-cache-roots\\s+\\.\\s+\\([^)]*\\)\\)/, \"\")
      unless content.include?(\"compiled-file-system-cache-root\")
        raise \"could not prepare Racket setup bootstrap config\"
      end

      (config_dir/\"config.rktd\").write content
      yield config_dir
    end
  end")

(define (replace-brew-setup-bootstrap-config-method content)
  (begin
    (define start-match
      (regexp-match-positions #px"  def with_setup_bootstrap_config\n" content))
    (define setup-match
      (regexp-match-positions #px"\n  def setup_system_cache\n" content))
    (unless setup-match
      (raise-user-error 'set-formula-source! "formula has no setup_system_cache method")
    ) ; end unless setup method
    (define setup-start (add1 (car (car setup-match))))
    (if start-match
        (string-append (substring content 0 (car (car start-match)))
                       brew-setup-bootstrap-config-method
                       "\n\n"
                       (substring content setup-start))
        (string-append (substring content 0 setup-start)
	                       brew-setup-bootstrap-config-method
	                       "\n\n"
	                       (substring content setup-start)))
  ) ; end begin replace-brew-setup-bootstrap-config-method
) ; end define replace-brew-setup-bootstrap-config-method

(define (replace-brew-configure-racket-method content)
  (begin
    (define start-match
      (or (regexp-match-positions #px"  def source_racket_config\n" content)
          (regexp-match-positions #px"  def configure_racket" content)))
    (unless start-match
      (raise-user-error 'set-formula-source! "formula has no configure_racket method to replace")
    ) ; end unless start match
    (define start (car (car start-match)))
    (define install-match (regexp-match-positions #px"\n  def install\n" content start))
    (unless install-match
      (raise-user-error 'set-formula-source! "formula configure_racket method is not followed by install")
    ) ; end unless install match
    (define install-start (car (car install-match)))
    (string-append (substring content 0 start)
                   brew-configure-racket-method
                   "\n"
                   (substring content install-start))
  ) ; end begin replace-brew-configure-racket-method
) ; end define replace-brew-configure-racket-method

(define (set-formula-source! c formula-path digest)
  (begin
    (assert-nonempty-file 'set-formula-source! formula-path)
    (define content (file->string formula-path))
    (define source-url-rx #px"(?m:^  url \"[^\"]+racket-minimal-[^\"]+-src[.]tgz\")")
    (define source-sha-rx #px"(?m:^  sha256 \"[0-9a-f]{64}\")")
    (define formula-version-rx #px"(?m:^  version \"[^\"]+\")")
    (define formula-version-line-rx #px"(?m:^  version \"[^\"]+\"\n)")
    (unless (= 1 (regexp-match-count source-url-rx content))
      (raise-user-error 'set-formula-source! "~a"
                        f"formula must contain exactly one source url line: {(clean-path-string formula-path)}")
    ) ; end unless exactly one source url
    (unless (= 1 (regexp-match-count source-sha-rx content))
      (raise-user-error 'set-formula-source! "~a"
                        f"formula must contain exactly one source sha256 line: {(clean-path-string formula-path)}")
    ) ; end unless exactly one source sha
    (when (> (regexp-match-count formula-version-rx content) 1)
      (raise-user-error 'set-formula-source! "~a"
                        f"formula must contain at most one version line: {(clean-path-string formula-path)}")
    ) ; end when too many version lines
    (define with-source-url
      (regexp-replace source-url-rx content (formula-source-url-line c))
    ) ; end define with-source-url
    (define without-version
      (if (regexp-match? formula-version-line-rx with-source-url)
          (regexp-replace formula-version-line-rx with-source-url "")
          with-source-url)
    ) ; end define without-version
    (define with-version
      (regexp-replace source-sha-rx
                      without-version
                      f"{(formula-version-line c)}
{(formula-source-sha256-line digest)}")
    ) ; end define with-version
    (define with-cache-root
      (string-replace with-version
                      "(compiled-file-system-cache-root . \\\"#{var}/cache/racket/compiled\\\")"
                      "(compiled-file-system-cache-root . \\\"#{prefix}/var/cache/racket/compiled\\\")")
    ) ; end define with-cache-root
    (define with-post-install
      (string-replace with-cache-root
                      "  def post_install
    system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"
    remove_precompiled_cache
  end"
                      "  def post_install
    system bin/\"raco\", \"setup\", \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"
  end")
    ) ; end define with-post-install
    (define with-system-cache-methods
      (string-replace with-post-install
                      "  def post_install
    system bin/\"raco\", \"setup\", \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"
  end

  def remove_precompiled_cache
    rm_r Dir[\"#{prefix}/**/compiled\"].sort_by(&:length).reverse
  end"
                      "  def system_cache_root
    prefix/\"var/cache/racket/compiled\"
  end

  def system_cache_roots
    [
      prefix/\"var/cache/racket/compiled#{share}/racket/collects\",
      prefix/\"var/cache/racket/compiled#{share}/racket/pkgs\",
    ]
  end

  def system_cache_populated?
    system_cache_roots.all? { |root| !Dir[\"#{root}/**/compiled/*.zo\"].empty? }
  end

  def setup_system_cache
    system bin/\"racket\", \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",
           \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"
  end

  def preserve_compiled_cache_dir?(path)
    path = Pathname(path).cleanpath
    preserved_roots = [system_cache_root].map(&:cleanpath)
    preserved_roots.any? do |root|
      path == root || path.to_s.start_with?(\"#{root}/\") || root.to_s.start_with?(\"#{path}/\")
    end
  end

  def remove_precompiled_cache
    Dir[\"#{prefix}/**/compiled\"].sort_by(&:length).reverse_each do |dir|
      next if preserve_compiled_cache_dir?(dir)
      next if dir.end_with?(\"/info-domain/compiled\")

      rm_r dir
    end
  end")
    ) ; end define with-system-cache-methods
    (define with-system-cache-methods/fallback
      (if (string-contains? with-system-cache-methods "def system_cache_roots")
          with-system-cache-methods
          (string-replace with-system-cache-methods
                          "  def post_install
    system bin/\"raco\", \"setup\", \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"
  end"
                          "  def system_cache_root
    prefix/\"var/cache/racket/compiled\"
  end

  def system_cache_roots
    [
      prefix/\"var/cache/racket/compiled#{share}/racket/collects\",
      prefix/\"var/cache/racket/compiled#{share}/racket/pkgs\",
    ]
  end

  def system_cache_populated?
    system_cache_roots.all? { |root| !Dir[\"#{root}/**/compiled/*.zo\"].empty? }
  end

  def setup_system_cache
    system bin/\"racket\", \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",
           \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"
  end"))
    ) ; end define with-system-cache-methods/fallback
    (define with-bottle-cache-setup
      (string-replace with-system-cache-methods/fallback
                      "    system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"
    remove_precompiled_cache
  end"
                      "    system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"
    # Bottles and source builds alike populate the system compiled cache and
    # prune ordinary compiled directories here: Homebrew rejects
    # `post_install` (FormulaAudit/InstallSteps) and its step DSL cannot
    # express the globbing and filtered removal below.
    setup_system_cache
    remove_precompiled_cache
  end")
    ) ; end define with-bottle-cache-setup
    (define with-cache-test
      (string-replace with-bottle-cache-setup
                      "    assert !Dir[\"#{prefix}/var/cache/racket/compiled/**/*.zo\"].empty?, \"system compiled cache is empty\""
                      "    assert system_cache_populated?, \"system compiled cache is empty\"")
    ) ; end define with-cache-test
	    (define with-homebrew-style
	      (string-replace
		       (string-replace with-cache-test
		                       "var/cache/racket/compiled#{prefix}/share"
		                       "var/cache/racket/compiled#{share}")
		       "    system bin/\"racket\", \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\", \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\""
		       "    system bin/\"racket\", \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",\n           \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"")
		    ) ; end define with-homebrew-style
	(define without-source-configure
	  (string-replace
	   (string-replace with-homebrew-style
	                   "    # Configure racket's package tool (raco) to use installation scope.
    config_entries = [
      \"(default-scope . \\\"installation\\\")\",
      \"(compiled-file-cache-roots . (user system))\",
      \"(compiled-file-system-cache-root . \\\"#{prefix}/var/cache/racket/compiled\\\")\",
    ].join(\" \")
    inreplace \"etc/config.rktd\", /\\)\\)\\n$/, \") \" + config_entries + \")\\n\"

"
	                   "")
	   "    config_entries = [
      \"(default-scope . \\\"installation\\\")\",
      \"(compiled-file-cache-roots . (user system))\",
      \"(compiled-file-system-cache-root . \\\"#{prefix}/var/cache/racket/compiled\\\")\",
    ].join(\" \")
    inreplace \"etc/config.rktd\", /\\)\\)\\n$/, \") \" + config_entries + \")\\n\"
"
	   "")
	) ; end define without-source-configure
	(define without-source-configure-call
	  (string-replace without-source-configure
	                  "    configure_racket source_racket_config

"
	                  "")
	) ; end define without-source-configure-call
	(define with-installed-configure-call
	  (string-replace without-source-configure-call
	                  "    system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"
    # Bottles and source builds alike"
	                  "    system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"
    configure_racket
    # Bottles and source builds alike")
	) ; end define with-installed-configure-call
		(define with-configure-method
		  (if (string-contains? with-installed-configure-call "def configure_racket")
		      (replace-brew-configure-racket-method with-installed-configure-call)
		      (string-replace with-installed-configure-call
		                      "  def system_cache_root
    prefix/\"var/cache/racket/compiled\"
  end"
		                      (string-append "  def system_cache_root
    prefix/\"var/cache/racket/compiled\"
  end

" brew-configure-racket-method)))
		) ; end define with-configure-method
		(define with-forced-raco-cache-root
		  (regexp-replace*
		   #px"    system bin/\"racket\", \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",
[[:space:]]*\"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"(?:, \"--no-launcher\")*"
		   with-configure-method
		   "    system bin/\"racket\", \"-U\", \"-R\", system_cache_root.to_s, \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",\n           \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"")
		) ; end define with-forced-raco-cache-root
		(define with-bootstrap-raco-cache-setup
		  (regexp-replace*
		   #px"    system bin/\"racket\", \"-U\", \"-R\", system_cache_root\\.to_s, \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",
[[:space:]]*(?:\"-j\", \"1\", )?\"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"(?:, \"--no-launcher\")*"
		   with-forced-raco-cache-root
		   "    with_setup_bootstrap_config do |config_dir|\n      system bin/\"racket\", \"-U\", \"-G\", config_dir.to_s, \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",\n             \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"\n    end")
		) ; end define with-bootstrap-raco-cache-setup
		(define with-cache-root-directory
		  (if (string-contains? with-bootstrap-raco-cache-setup "system_cache_root.mkpath")
		      with-bootstrap-raco-cache-setup
		      (string-replace with-bootstrap-raco-cache-setup
		                      "  def setup_system_cache
	"
		                      "  def setup_system_cache
    system_cache_root.mkpath
"))
		) ; end define with-cache-root-directory
		(define with-setup-bootstrap-config-method
		  (replace-brew-setup-bootstrap-config-method with-cache-root-directory)
		) ; end define with-setup-bootstrap-config-method
			(define with-no-launcher-cache-setup
			  (regexp-replace* #px"\"--no-pkg-deps\"(?:, \"--no-launcher\")*"
			                   with-setup-bootstrap-config-method
			                   "\"--no-pkg-deps\", \"--no-launcher\"")
			) ; end define with-no-launcher-cache-setup
			(define without-stale-block-no-launcher
			  (regexp-replace* #px"(?m:^    end(?:, \"--no-launcher\")+$)"
			                   with-no-launcher-cache-setup
			                   "    end")
			) ; end define without-stale-block-no-launcher
			(define with-info-domain-preserved
			  (if (string-contains? without-stale-block-no-launcher "info-domain/compiled")
			      without-stale-block-no-launcher
			      (string-replace without-stale-block-no-launcher
			                      "      next if preserve_compiled_cache_dir?(dir)

      rm_r dir"
			                      "      next if preserve_compiled_cache_dir?(dir)
      next if dir.end_with?(\"/info-domain/compiled\")

      rm_r dir"))
			) ; end define with-info-domain-preserved
			(define with-config-in-keg
			  (for/fold ([text with-info-domain-preserved])
			            ([old (in-list brew-etc-config-strings)]
			             [new (in-list brew-keg-config-strings)])
			    (string-replace text old new)
			  ) ; end for/fold config strings
			) ; end define with-config-in-keg
			(write-text-file!
			 formula-path
			 with-config-in-keg)
    (ensure-formula-docs-test! c formula-path)
    (validate-formula-file! c formula-path)
  ) ; end begin set-formula-source!
) ; end define set-formula-source!

(define (ensure-formula-docs-test! c formula-path)
  (begin
    (when (cfg-with-docs? c)
      (assert-nonempty-file 'ensure-formula-docs-test! formula-path)
      (define content (file->string formula-path))
      (unless (string-contains? content "raco docs --help")
        (unless (= 1 (regexp-match-count #px"(?m:^  test do\n)" content))
          (raise-user-error 'ensure-formula-docs-test! "~a"
                            f"formula must contain exactly one test block for docs test insertion: {(clean-path-string formula-path)}")
        ) ; end unless exactly one test block
        (write-text-file!
         formula-path
         (regexp-replace #px"(?m:^  test do\n)"
                         content
                         (string-append "  test do\n"
                                        (formula-docs-test-content (ruby-interpolate "bin")))))
      ) ; end unless docs test already present
      (validate-formula-file! c formula-path)
    ) ; end when docs enabled
  ) ; end begin ensure-formula-docs-test!
) ; end define ensure-formula-docs-test!

(define (ruby-interpolate expression)
  (string-append "#{" expression "}"))

(define (formula-content/full c digest)
  (begin
    (define version (cfg-source-version c))
    (define rb-prefix (ruby-interpolate "prefix"))
    (define rb-man (ruby-interpolate "man"))
    (define rb-libexec (ruby-interpolate "libexec"))
    (define rb-openssl-rpath (ruby-interpolate "formula_opt_lib(\"openssl@3\")"))
    (define rb-bin (ruby-interpolate "bin"))
    (define rb-lib (ruby-interpolate "lib"))
    (define rb-root (ruby-interpolate "root"))
    (define rb-share (ruby-interpolate "share"))
    (define rb-empty-home (ruby-interpolate "empty_home"))
    (define rb-test-script (ruby-interpolate "interactive_packages"))
    f"{(generated-code-notice "#")}class RacketAT9 < Formula
  desc \"Modern programming language in the Lisp/Scheme family\"
  homepage \"https://racket-lang.org/\"
  url \"{(formula-source-url c)}\"
  version \"{(cfg-formula-version c)}\"
  sha256 \"{digest}\"
  license any_of: [\"MIT\", \"Apache-2.0\"]

  livecheck do
    skip \"Private Racket fork releases are managed manually\"
  end

  uses_from_macos \"libffi\"

  on_linux do
    depends_on \"libedit\"
    depends_on \"ncurses\"
    depends_on \"zlib-ng-compat\"
  end

  # arm64 Racket runs crypto+TLS on the in-tree rktcrypto engine and loads no
  # OpenSSL; Intel builds still carry it pending rktcrypto perf validation.
  on_intel do
    depends_on \"openssl@3\"
  end

  # These files are amended when packages are installed or removed.
  skip_clean \"lib/racket/launchers.rktd\", \"lib/racket/mans.rktd\"

  # The config names this keg's own directories, so it stays in the keg.
  # Under HOMEBREW_PREFIX/etc an upgrade keeps the old version's file and
  # the new racket would load the old keg's packages and compiled cache.
  def racket_config
    libexec/\"racket/config.rktd\"
  end

  def system_cache_root
    prefix/\"var/cache/racket/compiled\"
  end

  def install
    cd \"src\" do
      args = %W[
        --disable-debug
        --disable-dependency-tracking
        --enable-origtree=no
        --enable-sharezo
        --enable-macprefix
        --prefix={rb-prefix}
        --mandir={rb-man}
        --sysconfdir={rb-libexec}
        --enable-useprefix
      ]

      if Hardware::CPU.intel?
        ENV[\"LDFLAGS\"] = \"-rpath {rb-openssl-rpath}\"
        ENV[\"LDFLAGS\"] = \"-Wl,-rpath={rb-openssl-rpath}\" if OS.linux?
      end

      system \"./configure\", *args
      system \"make\"
      system \"make\", \"install\"

      if OS.mac? && Hardware::CPU.intel?
        openssl_opt_lib = formula_opt_lib(\"openssl@3\")
        racket_libdir = lib/\"racket\"

        %w[libssl.3.dylib libcrypto.3.dylib].each do |dylib|
          path = racket_libdir/dylib
          path.unlink if path.exist?
        end

        ln_s openssl_opt_lib/\"libssl.3.dylib\",    racket_libdir/\"libssl.3.dylib\"
        ln_s openssl_opt_lib/\"libcrypto.3.dylib\", racket_libdir/\"libcrypto.3.dylib\"
      end
    end

    system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"

    config_entries = [
      \"(default-scope . \\\"installation\\\")\",
      \"(compiled-file-cache-roots . (user system))\",
      \"(compiled-file-system-cache-root . \\\"#{{system_cache_root}}\\\")\",
    ].join(\" \")
    content = racket_config.read
    %w[
      default-scope
      compiled-file-cache-roots
      compiled-file-system-cache-root
    ].each do |key|
      content = content.gsub(/\\s*\\(#{{Regexp.escape(key)}}\\s+\\.\\s+(?:\"[^\"]*\"|\\([^)]*\\)|[^\\s)]*)\\)/, \"\")
    end
    raise \"could not append Racket config entries\" unless content.sub!(/\\)\\s*\\z/, \" #{{config_entries}})\\n\")

    racket_config.atomic_write content

    # Bottles and source builds alike populate the system compiled cache and
    # prune ordinary compiled directories here: Homebrew rejects
    # `post_install` (FormulaAudit/InstallSteps) and its step DSL cannot
    # express the globbing and filtered removal below. The steps are inline
    # because Homebrew/SingleUseMethod rejects single-caller helpers.
    system_cache_root.mkpath
    with_setup_bootstrap_config do |config_dir|
      system bin/\"racket\", \"-U\", \"-G\", config_dir.to_s, \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",
             \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\", \"--no-launcher\"
    end

    preserved_root = system_cache_root.cleanpath
    Dir[\"{rb-prefix}/**/compiled\"].sort_by(&:length).reverse_each do |dir|
      path = Pathname(dir).cleanpath
      next if path == preserved_root
      next if path.to_s.start_with?(\"#{{preserved_root}}/\") || preserved_root.to_s.start_with?(\"#{{path}}/\")
      next if dir.end_with?(\"/info-domain/compiled\")

      rm_r dir
    end
  end

  def with_setup_bootstrap_config
    require \"tmpdir\"

    Dir.mktmpdir(\"racket-setup-bootstrap-config\") do |dir|
      config_dir = Pathname(dir)
      content = racket_config.read.gsub(/\\s*\\(compiled-file-cache-roots\\s+\\.\\s+\\([^)]*\\)\\)/, \"\")
      unless content.include?(\"compiled-file-system-cache-root\")
        raise \"could not prepare Racket setup bootstrap config\"
      end

      (config_dir/\"config.rktd\").write content
      yield config_dir
    end
  end

  def caveats
    <<~EOS
      This formula is intended to provide the active Homebrew `racket` and
      `raco` commands.

      If an official Racket formula or cask is already installed, remove it
      before installing this formula:
        brew uninstall minimal-racket
        brew uninstall --cask racket

      The installation scope lives in this version's keg. After an upgrade,
      install or link your own installation-scope packages again with
        raco pkg install --scope installation ...
      and repeat any `raco pkg config -i --set` settings.

      The Racket config is #{{racket_config}}. A
      #{{HOMEBREW_PREFIX}}/etc/racket directory left by an older version
      is not read and can be removed.
    EOS
  end

  test do
    require \"pty\"
    require \"timeout\"

    assert_match \"{version}\", shell_output(\"{rb-bin}/racket -e '(displayln (version))'\"){(if (cfg-with-docs? c) (formula-docs-test-content rb-bin) "")}
    config_dir = shell_output(\"{rb-bin}/racket -l racket/base -l setup/dirs -e '(display (find-config-dir))'\")
    assert_equal (libexec/\"racket\").to_s, File.expand_path(config_dir)
    output = shell_output(\"{rb-bin}/racket -e '(require racket/pvector) (displayln (pvector->list (pvector 1 2 3)))'\")
    assert_match \"(1 2 3)\", output
    system_cache_roots = [
      prefix/\"var/cache/racket/compiled{rb-share}/racket/collects\",
      prefix/\"var/cache/racket/compiled{rb-share}/racket/pkgs\",
    ]
    system_cache_roots.each do |root|
      refute_empty Dir[\"{rb-root}/**/compiled/*.zo\"], \"system compiled cache is empty: {rb-root}\"
    end

    empty_home = testpath/\"empty-home\"
    empty_home.mkpath
    output = shell_output(
      \"HOME={rb-empty-home} {rb-bin}/racket \" \\
      \"-e '(require racket/list racket/match racket/file) (displayln \\\"brew-empty-home-ok\\\")'\",
    )
    assert_match \"brew-empty-home-ok\", output

    interactive_packages = testpath/\"interactive-packages.rkt\"
    interactive_packages.write <<~RACKET
      #lang racket/base
      (for ([p '((\"main.rkt\" \"xrepl\")
                 (\"main.rkt\" \"expeditor\")
                 (\"pread.rkt\" \"readline\"))])
        (unless (collection-file-path (car p) (cadr p) #:fail (lambda _ #f))
          (error (cadr p) \"collection missing\")))
      (displayln \"interactive-packages-ok\")
    RACKET
    output = shell_output(\"{rb-bin}/racket {rb-test-script}\")
    assert_match \"interactive-packages-ok\", output

    output = shell_output(\"printf '1\\\\n' | {rb-bin}/racket\")
    assert_match \"Welcome to Racket v{version} [cs].\", output
    assert_match(/^> 1$/, output)

    output = shell_output(\"printf 'f\\\"hi\\\"\\\\n' | {rb-bin}/racket\")
    assert_match(/^> \"hi\"$/, output)

    pty_output = +\"\"
    read_available = lambda do |reader, timeout|
      loop do
        pty_output << Timeout.timeout(timeout) {{ reader.readpartial(4096) }}
        timeout = 0.1
      end
    rescue Timeout::Error, EOFError
      pty_output
    end
    read_until_result = lambda do |reader|
      loop do
        pty_output << Timeout.timeout(0.5) {{ reader.readpartial(4096) }}
        break if pty_output.include?(\"#t\")
      end
    rescue Timeout::Error, EOFError
      pty_output
    end
    Timeout.timeout(5) do
      PTY.spawn({{ \"TERM\" => \"xterm-256color\" }}, \"{rb-bin}/racket\") do |r, w, pid|
        read_available.call(r, 0.5)
        w.write \"\\n\"
        read_available.call(r, 0.5)
        w.puts \"(= 1 1)\"
        read_until_result.call(r)
        w.write \"\\x04\"
        Process.kill(\"KILL\", pid)
        Process.detach(pid)
      end
    end
    assert_match \"Welcome to Racket v{version} [cs].\", pty_output
    assert_match \"\\n#t\", pty_output
    refute_match(/no readline support/, pty_output)
    assert !pty_output.match?(/> \\r?\\n\\(/), \"empty input fell back to the plain REPL reader\"

    assert_match '(default-scope . \"installation\")', racket_config.read

    output = shell_output(\"{rb-bin}/racket -e '(require openssl) (displayln ssl-available?)'\")
    assert_match \"#t\", output

    output = shell_output(\"{rb-bin}/racket -e '(require racket/random/generator) (displayln rktrandom-available?)'\")
    assert_match \"#t\", output

    # TLS runs on the in-tree rktcrypto engine: requiring openssl must not
    # pull an OpenSSL shared library into the process on any architecture.
    # (Apple system frameworks transitively load /usr/lib/libssl.*, so on
    # macOS only Homebrew's OpenSSL counts as a violation.)
    if OS.mac?
      output = shell_output(\"DYLD_PRINT_LIBRARIES=1 {rb-bin}/racket -e '(require openssl)' 2>&1\")
      refute_match(%r{{openssl@3/.*/lib(ssl|crypto)}}, output)
    else
      output = shell_output(\"LD_DEBUG=libs {rb-bin}/racket -e '(require openssl)' 2>&1\")
      refute_match(/libssl|libcrypto/, output)
    end
  end
end
"
  ) ; end begin formula-content/full
) ; end define formula-content/full

(define (write-full-formula! c formula-path digest)
  (begin
    (make-directory* (path-only formula-path))
    (write-text-file! formula-path (formula-content/full c digest))
    (validate-formula-file! c formula-path)
  ) ; end begin write-full-formula!
) ; end define write-full-formula!

(define (validate-brew-tgz! c)
  (begin
    (define tgz-path (brew-output-tgz c))
    (assert-nonempty-file 'validate-brew-tgz! tgz-path)
    (unless (equal? (file-name-from-path tgz-path) (string->path (brew-source-tgz-name c)))
      (raise-user-error 'validate-brew-tgz! "~a"
                        f"brew source tgz name must be {(brew-source-tgz-name c)}: {(clean-path-string tgz-path)}")
    ) ; end unless brew tgz basename matches formula
    (validate-brew-tgz-content! c)
    (println/flush f"Validated brew source tgz: {(clean-path-string tgz-path)}")
  ) ; end begin validate-brew-tgz!
) ; end define validate-brew-tgz!

(define (validate-brew-artifact! c formula-path)
  (begin
    (validate-formula-file! c formula-path)
    (validate-brew-tgz! c)
    (define formula-digest (formula-sha256 formula-path))
    (define actual-digest (sha256-file (brew-output-tgz c)))
    (unless (string=? formula-digest actual-digest)
      (raise-user-error 'validate-brew-artifact! "~a"
                        f"formula sha256 {formula-digest} does not match generated tgz sha256 {actual-digest}")
    ) ; end unless formula sha matches tgz
    (println/flush f"Validated brew formula: {(clean-path-string formula-path)}")
  ) ; end begin validate-brew-artifact!
) ; end define validate-brew-artifact!

(define (print-brew-dry-run-plan! c packages)
  (begin
    (assert-brew-pb-boot-files! c)
    (println/flush f"Would stage brew source root: {(clean-path-string (brew-source-stage-root c))}")
    (println/flush f"Would stage brew source directory: {(clean-path-string (brew-source-dist-root c))}")
    (println/flush f"Would create brew source tgz: {(clean-path-string (brew-output-tgz c))}")
    (println/flush f"Would set Formula source URL: {(formula-source-url c)}")
    (println/flush f"Would set Formula bottle root URL: {(cfg-bottle-root-url c)}")
    (println/flush f"Would use Formula build mode: {(cfg-formula-build-mode c)}")
    (println/flush f"Would include brew docs: {(if (cfg-with-docs? c) "yes" "no")}")
    (println/flush f"Would include brew package count: {(number->string (length packages))}")
    (if (cfg-update-formula? c)
        (begin
          (println/flush f"Would generate brew formula: {(clean-path-string (brew-generated-formula c))}")
          (println/flush f"Would update brew formula: {(clean-path-string (cfg-formula c))}")
        ) ; end begin update formula plan
        (println/flush "Would skip brew formula update")
    ) ; end if formula update plan
  ) ; end begin print-brew-dry-run-plan!
) ; end define print-brew-dry-run-plan!

(define (prepare-generated-formula! c)
  (begin
    (assert-homebrew-tap! c)
    (define work-root (brew-work-root c))
    (define generated (brew-generated-formula c))
    (define original-digest
      (and (file-exists? (cfg-formula c))
           (sha256-file (cfg-formula c))))
    (reset-managed-dir! 'prepare-generated-formula! work-root)
    (make-directory* (path-only generated))
    (cond
      [(formula-mode-incremental? c)
       (unless original-digest
         (raise-user-error 'prepare-generated-formula! "~a"
                           f"incremental formula mode requires an existing formula: {(clean-path-string (cfg-formula c))}")
      ) ; end unless existing formula digest
       (copy-file (cfg-formula c) generated #t)
       (ensure-generated-code-notice! 'prepare-generated-formula! generated "#")
       (validate-formula-template! generated)]
      [(formula-mode-full? c)
       (void)]
      [else
       (raise-user-error 'prepare-generated-formula! "~a"
                         f"unsupported formula build mode: {(cfg-formula-build-mode c)}")]
    ) ; end cond formula mode
    (values generated original-digest)
  ) ; end begin prepare-generated-formula!
) ; end define prepare-generated-formula!

(define (install-generated-formula! c generated original-digest)
  (begin
    (define dest (cfg-formula c))
    (define dest-dir (path-only dest))
    (assert-homebrew-tap! c)
    (assert-writable-directory 'install-generated-formula! dest-dir)
    (validate-brew-artifact! c generated)
    (cond
      [original-digest
       (let ([current-digest (sha256-file dest)])
         (unless (string=? current-digest original-digest)
           (raise-user-error 'install-generated-formula! "~a"
                             f"refusing to replace formula because it changed during this run: {(clean-path-string dest)}")
         ) ; end unless formula unchanged
       ) ; end let current digest
      ]
      [(file-exists? dest)
       (raise-user-error 'install-generated-formula! "~a"
                         f"refusing to replace formula because it appeared during this run: {(clean-path-string dest)}")]
      [else
       (void)]
    ) ; end cond existing destination
    (define temp (make-temporary-file ".racket@9.rb.tmp~a" #f dest-dir))
    (copy-file generated temp #t)
    (validate-formula-file! c temp)
    (rename-file-or-directory temp dest #t)
    (validate-brew-artifact! c dest)
    (println/flush f"Installed brew formula: {(clean-path-string dest)}")
  ) ; end begin install-generated-formula!
) ; end define install-generated-formula!

(define (build-brew! c)
  (begin
    (define finalizers '())
    (define generated-formula #f)
    (define packages (brew-source-packages c))
    (println/flush f"Brew source packages: {(string-join packages " ")}")
    (when (cfg-dry-run? c)
      (assert-homebrew-tap! c)
      (print-brew-dry-run-plan! c packages)
    ) ; end when dry-run brew plan
    (unless (cfg-dry-run? c)
      (assert-homebrew-tap! c)
      (make-directory* (cfg-artifact-dir c))
      (when (cfg-update-formula? c)
        (define-values (generated original-digest)
          (prepare-generated-formula! c)
        ) ; end define-values generated/original-digest
        (set! generated-formula generated)
        (set! finalizers
              (list (lambda ()
                      (install-generated-formula! c generated original-digest)
                    ) ; end lambda install generated formula
              ) ; end list finalizer
        ) ; end set! finalizers
      ) ; end when update formula
      (define dist-root (stage-brew-source! c packages))
      (make-brew-tgz! c dist-root)
      (define digest (sha256-file (brew-output-tgz c)))
      (println/flush f"sha256: {digest}")
      (when (cfg-update-formula? c)
        (cond
          [(formula-mode-incremental? c)
           (set-formula-source! c generated-formula digest)
           (set-formula-bottle-root-url! c generated-formula)]
          [(formula-mode-full? c)
           (write-full-formula! c generated-formula digest)]
          [else
           (raise-user-error 'build-brew! "~a"
                             f"unsupported formula build mode: {(cfg-formula-build-mode c)}")]
        ) ; end cond formula mode
      ) ; end when update formula fields
    ) ; end unless dry-run prepare brew
    (when (and (cfg-dry-run? c) (cfg-update-formula? c))
      (set! generated-formula (brew-generated-formula c))
      (set! finalizers
            (list (lambda ()
                    (println/flush f"Would install brew formula: {(clean-path-string (cfg-formula c))}")
                  ) ; end lambda dry-run install notice
            ) ; end list dry-run finalizer
      ) ; end set! dry-run finalizers
    ) ; end when dry-run update formula
    (unless (cfg-dry-run? c)
      (if (cfg-update-formula? c)
          (validate-brew-artifact! c generated-formula)
          (validate-brew-tgz! c))
    ) ; end unless dry-run validate brew
    finalizers
  ) ; end begin build-brew!
) ; end define build-brew!

(define github-api-host "api.github.com")
(define github-api-version "2022-11-28")
(define github-max-request-attempts 5)

;; HTTP transport for the GitHub API: 'racket uses net/url over the running
;; Racket's own TLS stack; 'curl shells out to curl(1).  The release
;; workflow builds with a bootstrap bottle whose TLS stack may predate the
;; running source tree (9.3.5 cannot verify the RSA certificate of
;; uploads.github.com: its librktcrypto keep table lacked
;; rktcrypto_rsa_verify_msg), so CI selects curl with --http-client curl.
(define current-http-client (make-parameter 'racket))
(define http-client-names '("racket" "curl"))

;; Issues one request through curl and returns an input port carrying the
;; same bytes net/url's impure ports do: status line, header lines, blank
;; line, body.  Headers travel through a mode-600 temporary file (`-H
;; @file`) so the token never appears on a command line; `Expect:` is
;; cleared and HTTP/1.1 forced so the response holds exactly one header
;; block.  Redirects are not followed, matching the net/url path.
(define (curl-response-port method url headers data)
  (begin
    (define curl (or (find-executable-path "curl")
                     (raise-user-error 'curl-response-port "curl not found on PATH")))
    (define header-file (make-temporary-file "package-racket-headers-~a"))
    (define data-file (and data (make-temporary-file "package-racket-body-~a")))
    (dynamic-wind
      void
      (lambda ()
        (file-or-directory-permissions header-file #o600)
        (call-with-output-file header-file #:exists 'truncate
          (lambda (out)
            (for ([header (in-list headers)])
              (displayln header out)
            ) ; end for headers
            (displayln "Expect:" out)))
        (when data
          (call-with-output-file data-file #:exists 'truncate
            (lambda (out) (write-bytes data out))))
        (define args
          (append (list "-sS" "--http1.1" "-i" "-X" method "-H" f"@{header-file}")
                  (if data (list "--data-binary" f"@{data-file}") '())
                  (list (url->string url))))
        (define-values (sp out in err) (apply subprocess #f #f #f curl args))
        (close-output-port in)
        (define response (port->bytes out))
        (define err-text (port->string err))
        (close-input-port out)
        (close-input-port err)
        (subprocess-wait sp)
        (unless (zero? (subprocess-status sp))
          (raise-user-error 'curl-response-port "~a"
                            f"curl exited with status {(subprocess-status sp)}: {method} {(url->string url)}
{(string-trim err-text)}")
        ) ; end unless curl ok
        (open-input-bytes response))
      (lambda ()
        (when (file-exists? header-file) (delete-file header-file))
        (when (and data-file (file-exists? data-file)) (delete-file data-file)))
    ) ; end dynamic-wind curl request
  ) ; end begin curl-response-port
) ; end define curl-response-port

(define (read-single-rktd who path)
  (begin
    (assert-nonempty-file who path)
    (call-with-input-file path
      (lambda (in)
        (define datum (read in))
        (define next (read in))
        (unless (eof-object? next)
          (raise-user-error who "~a" f"file must contain exactly one Racket datum: {(clean-path-string path)}")
        ) ; end unless exactly one datum
        datum
      ) ; end lambda in
    ) ; end call-with-input-file
  ) ; end begin read-single-rktd
) ; end define read-single-rktd

(define (read-rktd-hash who path)
  (begin
    (define datum (read-single-rktd who path))
    (unless (hash? datum)
      (raise-user-error who "~a" f"config must be a hash: {(clean-path-string path)}")
    ) ; end unless hash config
    datum
  ) ; end begin read-rktd-hash
) ; end define read-rktd-hash

(define (resolve-config-path config-path value)
  (complete-path* (if (absolute-path? (string->path value))
                      value
                      (build-path (or (path-only config-path) (current-directory)) value))))

(define (config-required-string who config key)
  (begin
    (define value (hash-ref config key #f))
    (unless (and (string? value) (not (string=? value "")))
      (raise-user-error who "~a" f"missing non-empty string config key: {key}")
    ) ; end unless required string
    value
  ) ; end begin config-required-string
) ; end define config-required-string

(define (config-required-boolean who config key)
  (begin
    (define value (hash-ref config key #f))
    (unless (boolean? value)
      (raise-user-error who "~a" f"missing boolean config key: {key}")
    ) ; end unless required boolean
    value
  ) ; end begin config-required-boolean
) ; end define config-required-boolean

(define (config-required-list who config key)
  (begin
    (define value (hash-ref config key #f))
    (unless (list? value)
      (raise-user-error who "~a" f"missing list config key: {key}")
    ) ; end unless required list
    value
  ) ; end begin config-required-list
) ; end define config-required-list

(define (config-optional-string who config key default)
  (begin
    (define value (hash-ref config key default))
    (unless (and (string? value) (not (string=? value "")))
      (raise-user-error who "~a" f"config key must be a non-empty string: {key}")
    ) ; end unless optional string
    value
  ) ; end begin config-optional-string
) ; end define config-optional-string

(define (config-optional-boolean who config key default)
  (begin
    (define value (hash-ref config key default))
    (unless (boolean? value)
      (raise-user-error who "~a" f"config key must be boolean: {key}")
    ) ; end unless boolean
    value
  ) ; end begin config-optional-boolean
) ; end define config-optional-boolean

(define (assert-rpm-repo-id value)
  (unless (and (string? value)
               (regexp-match? #px"^[A-Za-z0-9_.:-]+$" value))
    (raise-user-error 'rpm-repo-config "~a"
                      f"rpm-repo-id must contain only letters, digits, _, ., :, or -: {value}")
  ) ; end unless valid rpm repo id
  value)

(define (assert-rpm-repo-name value)
  (when (or (string-contains? value "\n")
            (string-contains? value "\r"))
    (raise-user-error 'rpm-repo-config "rpm-repo-name must be a single line")
  ) ; end when newline in rpm repo name
  value)

(define (assert-rpm-repo-baseurl value)
  (begin
    (unless (regexp-match? #px"^(https?|file)://" value)
      (raise-user-error 'rpm-repo-config "~a"
                        f"rpm-repo-baseurl must start with https://, http://, or file://: {value}")
    ) ; end unless supported repo baseurl
    (when (or (string-contains? value " ")
              (string-contains? value "\"")
              (string-contains? value "'")
              (string-contains? value "\n")
              (string-contains? value "\r"))
      (raise-user-error 'rpm-repo-config "~a"
                        f"rpm-repo-baseurl contains unsafe characters: {value}")
    ) ; end when unsafe repo baseurl
    value
  ) ; end begin assert-rpm-repo-baseurl
) ; end define assert-rpm-repo-baseurl

(define (config-or-cli-boolean who config key cli-value default)
  (if (eq? cli-value 'unset)
      (config-optional-boolean who config key default)
      cli-value))

(define (read-deb-repo-config-values config-path)
  (begin
    (define raw (read-rktd-hash 'deb-repo-config config-path))
    (define root-value
      (config-required-string 'deb-repo-config raw 'deb-repo-root))
    (define root (resolve-config-path config-path root-value))
    (define system
      (assert-deb-system
       (config-required-string 'deb-repo-config raw 'deb-system)))
    (define release
      (assert-deb-release
       (config-required-string 'deb-repo-config raw 'deb-release)))
    (define arch
      (normalize-deb-arch
       (config-required-string 'deb-repo-config raw 'deb-arch)))
    (values root system release arch)
  ) ; end begin read-deb-repo-config-values
) ; end define read-deb-repo-config-values

(define (read-rpm-repo-config-values config-path root-arg id-arg name-arg baseurl-arg
                                     enabled-arg gpgcheck-arg)
  (begin
    (define raw (read-rktd-hash 'rpm-repo-config config-path))
    (define root-value (or root-arg
                           (config-required-string 'rpm-repo-config raw 'rpm-repo-root)))
    (define root (if root-arg
                     (complete-path* root-value)
                     (resolve-config-path config-path root-value)))
    (define id
      (assert-rpm-repo-id
       (or id-arg
           (config-required-string 'rpm-repo-config raw 'rpm-repo-id))))
    (define name
      (assert-rpm-repo-name
       (or name-arg
           (config-required-string 'rpm-repo-config raw 'rpm-repo-name))))
    (define baseurl
      (assert-rpm-repo-baseurl
       (or baseurl-arg
           (config-required-string 'rpm-repo-config raw 'rpm-repo-baseurl))))
    (define enabled?
      (config-or-cli-boolean 'rpm-repo-config raw 'rpm-repo-enabled enabled-arg #t))
    (define gpgcheck?
      (config-or-cli-boolean 'rpm-repo-config raw 'rpm-repo-gpgcheck gpgcheck-arg #f))
    (values root id name baseurl enabled? gpgcheck?)
  ) ; end begin read-rpm-repo-config-values
) ; end define read-rpm-repo-config-values

(define (split-github-repo who repo)
  (match (string-split repo "/")
    [(list owner name)
     (when (or (string=? owner "") (string=? name ""))
       (raise-user-error who "~a" f"GitHub repo must be OWNER/REPO: {repo}")
     ) ; end when empty owner/name
     (values owner name)]
    [_ (raise-user-error who "~a" f"GitHub repo must be OWNER/REPO: {repo}")]
  ) ; end match repo pieces
) ; end define split-github-repo

(define (safe-secret-preview value)
  (begin
    (define text
      (with-output-to-string
        (lambda ()
          (write value)
        ) ; end lambda write value
      ) ; end with-output-to-string
    ) ; end define text
    (define len (string-length text))
    (if (<= len 8)
        f"stringified length {len}, preview \"{text}\""
        f"stringified length {len}, preview hidden")
  ) ; end begin safe-secret-preview
) ; end define safe-secret-preview

(define (assert-secret-file-mode! path)
  (begin
    (define bits (file-or-directory-permissions path 'bits))
    (when (not (zero? (bitwise-and bits #o077)))
      (raise-user-error 'read-github-token "~a"
                        f"token file must not be group/world readable or writable; run chmod 600 {(shell-quote (clean-path-string path))}")
    ) ; end when unsafe secret file permissions
  ) ; end begin assert-secret-file-mode!
) ; end define assert-secret-file-mode!

(define (read-github-token token-file)
  (if (and (pair? token-file) (eq? (car token-file) 'env))
      (read-github-token/env (cdr token-file))
      (read-github-token/file token-file)))

(define (read-github-token/env name)
  (begin
    (define value (getenv name))
    (unless (and value (not (string=? (string-trim value) "")))
      (raise-user-error 'read-github-token "~a"
                        f"environment variable named by --token-env is unset or empty: {name}")
    ) ; end unless token present
    (string-trim value)
  ) ; end begin read-github-token/env
) ; end define read-github-token/env

(define (read-github-token/file token-file)
  (begin
    (assert-nonempty-file 'read-github-token token-file)
    (assert-secret-file-mode! token-file)
    (define datum
      (with-handlers ([exn:fail?
                       (lambda (exn)
                         (raise-user-error 'read-github-token "~a"
                                           f"could not read token file as one Racket datum: {(clean-path-string token-file)}")
                       )])
        (read-single-rktd 'read-github-token token-file)))
    (unless (string? datum)
      (raise-user-error 'read-github-token "~a"
                        f"token file must contain a string datum, got non-string value ({(safe-secret-preview datum)}): {(clean-path-string token-file)}")
    ) ; end unless token string
    (define token (string-trim datum))
    (when (string=? token "")
      (raise-user-error 'read-github-token "~a" f"token file string is empty: {(clean-path-string token-file)}")
    ) ; end when empty token
    token
  ) ; end begin read-github-token/file
) ; end define read-github-token/file

(define (github-request-path parts #:query [query ""])
  (begin
    (define path f"/{(string-join (map uri-encode parts) "/")}")
    (if (string=? query "")
        path
        f"{path}?{query}")
  ) ; end begin github-request-path
) ; end define github-request-path

(define (https-url->host/path who url)
  (match (regexp-match #px"^https://([^/]+)(/.*)?$" url)
    [(list _ host path)
     (values host (if path path "/"))]
    [_ (raise-user-error who "~a" f"expected https URL from GitHub API: {url}")]
  ) ; end match url
) ; end define https-url->host/path

(define (github-release-download-url-values who url)
  (match (regexp-match #px"^https://github[.]com/([^/]+)/([^/]+)/releases/download/([^/]+)/([^/?#]+)" url)
    [(list _ owner repo tag asset-name)
     (values owner repo tag asset-name)]
    [_ (raise-user-error who "~a"
                         f"expected GitHub release download URL: {url}")]
  ) ; end match GitHub release URL
) ; end define github-release-download-url-values

(define (http-status-code status)
  (begin
    (define pieces (string-split (bytes->string/utf-8 status)))
    (cond
      [(>= (length pieces) 2)
       (or (string->number (second pieces))
           (raise-user-error 'http-status-code "~a" f"could not parse HTTP status: {(bytes->string/utf-8 status)}"))]
      [else
       (raise-user-error 'http-status-code "~a" f"could not parse HTTP status: {(bytes->string/utf-8 status)}")]
    ) ; end cond status pieces
  ) ; end begin http-status-code
) ; end define http-status-code

(define (safe-response-body body)
  (define trimmed (string-trim body))
  (if (> (string-length trimmed) 1000)
      f"{(substring trimmed 0 1000)}..."
      trimmed))

(define (github-header-value headers name)
  (for/or ([header (in-list headers)])
    (define text (bytes->string/utf-8 header))
    (match (regexp-match #px"^([^:]+):[ \t]*(.*)$" text)
      [(list _ key value)
       (and (string-ci=? key name) value)]
      [_ #f]
    ) ; end match header
  ) ; end for/or header value
) ; end define github-header-value

(define (github-headers token accept)
  (append
   (list "User-Agent: package-racket"
         f"Accept: {accept}"
         f"X-GitHub-Api-Version: {github-api-version}")
   (if (and (string? token)
            (not (string=? token "")))
       (list f"Authorization: Bearer {token}")
       '()))
) ; end define github-headers

(define (strip-http-line-cr line)
  (regexp-replace #rx"\r$" line ""))

(define (github-response-port method url headers data)
  (begin
    (unless (member method '("GET" "DELETE" "POST"))
      (raise-user-error 'github-response-port "~a" f"unsupported HTTP method: {method}")
    ) ; end unless known method
    (when (and (string=? method "POST") (not data))
      (raise-user-error 'github-response-port "POST requires request data")
    ) ; end when post without data
    (case (current-http-client)
      [(curl) (curl-response-port method url headers data)]
      [else
       (match method
         ["GET" (get-impure-port url headers)]
         ["DELETE" (delete-impure-port url headers)]
         ["POST" (post-impure-port url data headers)]
       ) ; end match method
      ]
    ) ; end case http client
  ) ; end begin github-response-port
) ; end define github-response-port

(define (read-github-impure-response! who port)
  (begin
    (define raw-status (read-line port 'any))
    (when (eof-object? raw-status)
      (raise-user-error who "HTTP response ended before status line")
    ) ; end when missing status line
    (define status-line (strip-http-line-cr raw-status))
    (define headers
      (let loop ([acc '()])
        (define raw-line (read-line port 'any))
        (cond
          [(eof-object? raw-line)
           (raise-user-error who "HTTP response ended before headers completed")]
          [else
           (define line (strip-http-line-cr raw-line))
           (if (string=? line "")
               (reverse acc)
               (loop (cons (string->bytes/utf-8 line) acc)))]
        ) ; end cond header line
      ) ; end let loop headers
    ) ; end define headers
    (values (string->bytes/utf-8 status-line) headers port)
  ) ; end begin read-github-impure-response!
) ; end define read-github-impure-response!

(define (http-send/port! who method host path headers data)
  (let loop ([attempt 1])
    (with-handlers ([exn:fail?
                     (lambda (exn)
                       (cond
                         [(< attempt github-max-request-attempts)
                          (sleep (min attempt 5))
                          (loop (add1 attempt))]
                         [else
                          (raise-user-error who "~a"
                                            f"HTTP request failed after {attempt} attempts: {method} https://{host}{path}
{(exn-message exn)}")]
                       ) ; end cond retry
                     )])
      (define url (string->url f"https://{host}{path}"))
      (define response-port (github-response-port method url headers data))
      (read-github-impure-response! who response-port))
  ) ; end let loop http send
) ; end define http-send/port!

(define (github-json-request! who method host path token
                              #:data [data #f]
                              #:content-type [content-type #f]
                              #:ok [ok-statuses '(200)])
  (begin
    (define headers
      (append (github-headers token "application/vnd.github+json")
              (if content-type (list f"Content-Type: {content-type}") '())
              (if data (list f"Content-Length: {(bytes-length data)}") '())))
    (define-values (status header-lines body-port)
      (http-send/port! who method host path headers data)
    ) ; end define-values response
    (define code (http-status-code status))
    (define body (port->string body-port))
    (close-input-port body-port)
    (unless (member code ok-statuses =)
      (raise-user-error who "~a"
                        f"GitHub API request failed: {method} https://{host}{path}
status: {(bytes->string/utf-8 status)}
body: {(safe-response-body body)}")
    ) ; end unless ok status
    (if (string=? (string-trim body) "")
        #f
        (string->jsexpr body))
  ) ; end begin github-json-request!
) ; end define github-json-request!

(define (github-download-asset! who owner repo asset-id token dest)
  (begin
    (define api-path
      (github-request-path (list "repos" owner repo "releases" "assets" (number->string asset-id))))
    (let loop ([host github-api-host]
               [path api-path]
               [headers (github-headers token "application/octet-stream")]
               [redirects 0])
      (when (> redirects 5)
        (raise-user-error who "too many redirects while downloading GitHub release asset")
      ) ; end when too many redirects
      (define-values (status header-lines body-port)
        (http-send/port! who "GET" host path headers #f)
      ) ; end define-values download response
      (define code (http-status-code status))
      (cond
        [(= code 200)
         (make-directory* (or (path-only dest) (current-directory)))
         (call-with-output-file dest
           #:exists 'truncate/replace
           (lambda (out)
             (copy-port body-port out)
           ) ; end lambda copy download
         ) ; end call-with-output-file dest
         (close-input-port body-port)]
        [(member code '(301 302 303 307 308) =)
         (define location (github-header-value header-lines "Location"))
         (close-input-port body-port)
         (unless location
           (raise-user-error who "~a" f"GitHub redirect missing Location header: {code}")
         ) ; end unless location
         (define-values (next-host next-path)
           (https-url->host/path who location)
         ) ; end define-values next url
         (loop next-host next-path (list "User-Agent: package-racket") (add1 redirects))]
        [else
         (define body (port->string body-port))
         (close-input-port body-port)
         (raise-user-error who "~a"
                           f"GitHub asset download failed: {code}
body: {(safe-response-body body)}")]
      ) ; end cond download response
    ) ; end let loop
  ) ; end begin github-download-asset!
) ; end define github-download-asset!

;; The release for `tag`, created when `create?` and it does not exist
(define (github-release-by-tag/create! who owner repo tag token create? prerelease?)
  (begin
    (define found
      (github-json-request! who
                            "GET"
                            github-api-host
                            (github-request-path (list "repos" owner repo "releases" "tags" tag))
                            token
                            #:ok '(200 404)))
    (cond
      [(and (hash? found) (hash-ref found 'id #f)) found]
      [create?
       (println/flush f"Creating GitHub release for tag: {tag}")
       (github-json-request! who
                             "POST"
                             github-api-host
                             (github-request-path (list "repos" owner repo "releases"))
                             token
                             #:data (jsexpr->bytes (hash 'tag_name tag
                                                         'name tag
                                                         'prerelease (and prerelease? #t)
                                                         'draft #f))
                             #:content-type "application/json"
                             #:ok '(201))]
      [else
       (raise-user-error who "~a" f"no GitHub release for tag {tag} in {owner}/{repo}; pass --create-release to create it")]
    ) ; end cond found
  ) ; end begin github-release-by-tag/create!
) ; end define github-release-by-tag/create!

(define (github-release-by-tag! owner repo tag token)
  (github-json-request!
   'github-release-by-tag!
   "GET"
   github-api-host
   (github-request-path (list "repos" owner repo "releases" "tags" tag))
   token))

(define (github-release-assets! owner repo release-id token)
  (github-json-request!
   'github-release-assets!
   "GET"
   github-api-host
   (github-request-path (list "repos" owner repo "releases" (number->string release-id) "assets")
                        #:query "per_page=100")
   token))

(define (github-upload-asset! upload-url asset-name asset-path token
                              #:content-type [content-type "application/octet-stream"])
  (begin
    (define clean-upload-url (regexp-replace #rx"\\{.*\\}$" upload-url ""))
    (define-values (host path)
      (https-url->host/path 'github-upload-asset! f"{clean-upload-url}?name={(uri-encode asset-name)}")
    ) ; end define-values upload endpoint
    (define data (file->bytes asset-path))
    (github-json-request!
     'github-upload-asset!
     "POST"
     host
     path
     token
     #:data data
     #:content-type content-type
     #:ok '(201))
  ) ; end begin github-upload-asset!
) ; end define github-upload-asset!

(define (github-delete-asset! owner repo asset-id token)
  (github-json-request!
   'github-delete-asset!
   "DELETE"
   github-api-host
   (github-request-path (list "repos" owner repo "releases" "assets" (number->string asset-id)))
   token
   #:ok '(204)))

(define (release-asset-by-name assets asset-name)
  (begin
    (define matches
      (filter (lambda (asset)
                (string=? (hash-ref asset 'name "") asset-name))
              assets))
    (when (> (length matches) 1)
      (raise-user-error 'release-asset-by-name "~a"
                        f"release has multiple assets named {asset-name}; refusing to continue")
    ) ; end when duplicate assets
    (and (pair? matches) (car matches))
  ) ; end begin release-asset-by-name
) ; end define release-asset-by-name

(define (github-asset-digest-sha256 digest)
  (and (string? digest)
       (match (regexp-match #px"^sha256:([0-9A-Fa-f]{64})$" digest)
         [(list _ sha) (string-downcase sha)]
         [_ #f]))
) ; end define github-asset-digest-sha256

(define (github-release-asset-sha256/digest who owner repo tag asset-name)
  (with-handlers ([exn:fail?
                   (lambda (exn)
                     (println/flush
                      f"Could not read GitHub release asset digest; will download Source0 to calculate sha256: {(exn-message exn)}")
                     #f)])
    (define release (github-release-by-tag! owner repo tag ""))
    (define release-id (hash-ref release 'id))
    (define assets (github-release-assets! owner repo release-id ""))
    (define asset (release-asset-by-name assets asset-name))
    (and asset
         (github-asset-digest-sha256 (hash-ref asset 'digest #f)))
  ) ; end with-handlers GitHub release digest
) ; end define github-release-asset-sha256/digest

(define (download-https-url! who url dest)
  (begin
    (define-values (initial-host initial-path)
      (https-url->host/path who url)
    ) ; end define-values initial URL parts
    (let loop ([host initial-host]
               [path initial-path]
               [redirects 0])
      (when (> redirects 5)
        (raise-user-error who "~a" f"too many redirects while downloading: {url}")
      ) ; end when too many redirects
      (define-values (status header-lines body-port)
        (http-send/port! who "GET" host path (list "User-Agent: package-racket") #f)
      ) ; end define-values download response
      (define code (http-status-code status))
      (cond
        [(= code 200)
         (make-directory* (or (path-only dest) (current-directory)))
         (call-with-output-file dest
           #:exists 'truncate/replace
           (lambda (out)
             (copy-port body-port out)
           ) ; end lambda copy URL body
         ) ; end call-with-output-file dest
         (close-input-port body-port)]
        [(member code '(301 302 303 307 308) =)
         (define location (github-header-value header-lines "Location"))
         (close-input-port body-port)
         (unless location
           (raise-user-error who "~a" f"HTTP redirect missing Location header: {code}")
         ) ; end unless location header
         (cond
           [(string-prefix? location "https://")
            (define-values (next-host next-path)
              (https-url->host/path who location)
            ) ; end define-values absolute redirect
            (loop next-host next-path (add1 redirects))]
           [(string-prefix? location "/")
            (loop host location (add1 redirects))]
           [else
            (raise-user-error who "~a" f"unsupported redirect Location: {location}")]
         ) ; end cond redirect location
        ]
        [else
         (define body (port->string body-port))
         (close-input-port body-port)
         (raise-user-error who "~a"
                           f"download failed: {code} https://{host}{path}
body: {(safe-response-body body)}")]
      ) ; end cond response status
    ) ; end let loop
  ) ; end begin download-https-url!
) ; end define download-https-url!

(define (resolve-rpm-source-sha256! c source-url)
  (begin
    (define local-source (brew-output-tgz c))
    (cond
      [(file-exists? local-source)
       (define sha (sha256-file local-source))
       (println/flush f"RPM Source0 sha256 from local artifact: {sha}")
       sha]
      [else
       (define-values (owner repo tag asset-name)
         (github-release-download-url-values 'resolve-rpm-source-sha256! source-url)
       ) ; end define-values release URL parts
       (define remote-digest
         (github-release-asset-sha256/digest 'resolve-rpm-source-sha256!
                                             owner
                                             repo
                                             tag
                                             asset-name)
       ) ; end define remote digest
       (cond
         [remote-digest
          (println/flush f"RPM Source0 sha256 from GitHub release digest: {remote-digest}")
          remote-digest]
         [else
          (define source-dir (build-path (cfg-work-dir c) "rpm-source"))
          (define downloaded-source (build-path source-dir asset-name))
          (reset-managed-dir! 'resolve-rpm-source-sha256! source-dir)
          (println/flush f"Downloading RPM Source0 for sha256: {source-url}")
          (download-https-url! 'resolve-rpm-source-sha256! source-url downloaded-source)
          (assert-nonempty-file 'resolve-rpm-source-sha256! downloaded-source)
          (define sha (sha256-file downloaded-source))
          (println/flush f"RPM Source0 sha256 from downloaded artifact: {sha}")
          sha]
       ) ; end cond remote digest
      ]
    ) ; end cond local or remote source
  ) ; end begin resolve-rpm-source-sha256!
) ; end define resolve-rpm-source-sha256!

(define (release-upload-config c who config-path repo-arg tag-arg asset-arg token-file-arg
                               repo-key tag-key asset-key token-key
                               default-tag default-asset-name)
  (begin
    (define raw (read-rktd-hash who config-path))
    (define repo (or repo-arg
                     (config-required-string who raw repo-key)))
    (define tag (or tag-arg
                    (config-optional-string who raw tag-key default-tag)))
    (define asset-name (or asset-arg
                           (config-optional-string who raw asset-key default-asset-name)))
    (define token-file-value (or token-file-arg
                                 (config-optional-string who raw token-key "secret/ghtoken.rktd")))
    ;; `token-file` is either a path or `(env . NAME)` when `--token-env` is
    ;; given; `read-github-token` accepts both
    (define token-file (if (cfg-release-token-env c)
                           (cons 'env (cfg-release-token-env c))
                           (resolve-config-path config-path token-file-value)))
    (define replace? (if (eq? (cfg-replace-release-asset c) 'unset)
                         (config-optional-boolean who raw 'replace-release-asset #f)
                         (cfg-replace-release-asset c)))
    (hash 'repo repo
          'tag tag
          'asset-name asset-name
          'token-file token-file
          'replace? replace?
          'config-path config-path)
  ) ; end begin release-upload-config
) ; end define release-upload-config

(define (source-release-config c)
  (release-upload-config c
                         'source-release-config
                         (cfg-source-release-config c)
                         (cfg-source-release-repo c)
                         (cfg-source-release-tag c)
                         (cfg-source-release-asset c)
                         (cfg-source-release-token-file c)
                         'source-release-repo
                         'source-release-tag
                         'source-release-asset
                         'source-release-token-file
                         (source-release-default-tag c)
                         (brew-source-tgz-name c)))

(define (apt-release-config c)
  (release-upload-config c
                         'apt-release-config
                         (cfg-apt-release-config c)
                         (cfg-apt-release-repo c)
                         (cfg-apt-release-tag c)
                         (cfg-apt-release-asset c)
                         (cfg-apt-release-token-file c)
                         'apt-release-repo
                         'apt-release-tag
                         'apt-release-asset
                         'apt-release-token-file
                         (apt-release-default-tag c)
                         (apt-deb-name c)))

(define (validate-source-release-artifact! c asset-name)
  (begin
    (define asset-path (build-path (cfg-artifact-dir c) asset-name))
    (assert-nonempty-file 'validate-source-release-artifact! asset-path)
    (unless (equal? (file-name-from-path asset-path) (string->path asset-name))
      (raise-user-error 'validate-source-release-artifact! "~a"
                        f"source release asset path basename does not match config asset name: {(clean-path-string asset-path)}")
    ) ; end unless asset basename
    asset-path
  ) ; end begin validate-source-release-artifact!
) ; end define validate-source-release-artifact!

(define (validate-apt-release-artifact! c asset-name)
  (begin
    (define asset-path (build-path (cfg-artifact-dir c) asset-name))
    (assert-nonempty-file 'validate-apt-release-artifact! asset-path)
    (unless (regexp-match? #rx"[.]deb$" asset-name)
      (raise-user-error 'validate-apt-release-artifact! "~a"
                        f"apt release asset must end with .deb: {asset-name}")
    ) ; end unless deb asset name
    (unless (equal? (file-name-from-path asset-path) (string->path asset-name))
      (raise-user-error 'validate-apt-release-artifact! "~a"
                        f"apt release asset path basename does not match config asset name: {(clean-path-string asset-path)}")
    ) ; end unless asset basename
    (validate-deb! c asset-path)
    asset-path
  ) ; end begin validate-apt-release-artifact!
) ; end define validate-apt-release-artifact!

(define (assert-release-asset-matches-producer! who producer-name expected-name asset-name)
  (unless (string=? asset-name expected-name)
    (raise-user-error who "~a"
                      f"{asset-name} does not match {producer-name} output {expected-name}; refusing to upload a stale or unrelated release asset")
  ) ; end unless asset matches producer
) ; end define assert-release-asset-matches-producer!

(define (verify-uploaded-asset! owner repo token asset-id expected-sha)
  (begin
    (define tmp (make-temporary-file "package-racket-release-asset~a"))
    (github-download-asset! 'verify-uploaded-asset! owner repo asset-id token tmp)
    (define actual-sha (sha256-file tmp))
    (delete-file tmp)
    (unless (string=? actual-sha expected-sha)
      (raise-user-error 'verify-uploaded-asset! "~a"
                        f"uploaded asset sha256 {actual-sha} does not match local sha256 {expected-sha}")
    ) ; end unless uploaded sha matches
  ) ; end begin verify-uploaded-asset!
) ; end define verify-uploaded-asset!

(define (release-asset-current? existing local-sha)
  (and existing
       (string=? (hash-ref existing 'digest "")
                 f"sha256:{local-sha}")))

(define (verify-uploaded-asset-digest! owner repo-name token uploaded expected-sha)
  (begin
    (define uploaded-id (hash-ref uploaded 'id))
    (define uploaded-digest (hash-ref uploaded 'digest #f))
    (cond
      [(and (string? uploaded-digest)
            (string=? uploaded-digest f"sha256:{expected-sha}"))
       (println/flush f"Uploaded asset digest matches local sha256: {uploaded-digest}")]
      [(string? uploaded-digest)
       (raise-user-error 'verify-uploaded-asset! "~a"
                         f"uploaded asset digest {uploaded-digest} does not match local sha256 {expected-sha}")]
      [else
       (verify-uploaded-asset! owner repo-name token uploaded-id expected-sha)]
    ) ; end cond digest
  ) ; end begin verify-uploaded-asset-digest!
) ; end define verify-uploaded-asset-digest!

(define (upload-github-release-asset-real! who owner repo-name tag asset-name asset-path local-sha
                                           token-file replace? content-type
                                           #:create? [create? #f] #:prerelease? [prerelease? #f])
  (begin
    (define token (read-github-token token-file))
    (define release (github-release-by-tag/create! who owner repo-name tag token create? prerelease?))
    (define release-id (hash-ref release 'id))
    (define upload-url (hash-ref release 'upload_url))
    (define assets (github-release-assets! owner repo-name release-id token))
    (define existing (release-asset-by-name assets asset-name))
    (define existing-current? (release-asset-current? existing local-sha))
    (when existing
      (define existing-id (hash-ref existing 'id))
      (define existing-digest (hash-ref existing 'digest #f))
      (cond
        [(and (string? existing-digest)
              (string=? existing-digest f"sha256:{local-sha}"))
         (println/flush f"Release asset already matches local sha256: {asset-name}")]
        [replace?
         (println/flush f"Deleting existing release asset before upload: {asset-name}")
         (github-delete-asset! owner repo-name existing-id token)]
        [else
         (raise-user-error who "~a"
                           f"release asset already exists and differs; set replace-release-asset to #t: {asset-name}")]
      ) ; end cond existing asset
    ) ; end when existing asset
    (unless existing-current?
      (println/flush f"Uploading GitHub release asset: {asset-name}")
      (let ([uploaded (github-upload-asset! upload-url asset-name asset-path token
                                            #:content-type content-type)])
        (verify-uploaded-asset-digest! owner repo-name token uploaded local-sha)
        (println/flush f"Uploaded and verified GitHub release asset: {asset-name}")
      ) ; end let uploaded asset
    ) ; end unless existing current
  ) ; end begin upload-github-release-asset-real!
) ; end define upload-github-release-asset-real!

(define (upload-source-release-real! owner repo-name tag asset-name asset-path local-sha token-file replace?
                                     #:create? [create? #f] #:prerelease? [prerelease? #f])
  (upload-github-release-asset-real! 'upload-source-release!
                                     owner
                                     repo-name
                                     tag
                                     asset-name
                                     asset-path
                                     local-sha
                                     token-file
                                     replace?
                                     "application/gzip"
                                     #:create? create?
                                     #:prerelease? prerelease?))

(define (upload-source-release! c)
  (begin
    (define config (source-release-config c))
    (define repo (hash-ref config 'repo))
    (define tag (hash-ref config 'tag))
    (define asset-name (hash-ref config 'asset-name))
    (define token-file (hash-ref config 'token-file))
    (define replace? (hash-ref config 'replace?))
    (define produced-by-brew? (target-selected? c "brew"))
    (when produced-by-brew?
      (assert-release-asset-matches-producer! 'upload-source-release!
                                              "brew"
                                              (brew-source-tgz-name c)
                                              asset-name)
    ) ; end when produced by brew
    (define asset-path (build-path (cfg-artifact-dir c) asset-name))
    (define dry-run-planned? (and (cfg-dry-run? c) produced-by-brew?))
    (unless dry-run-planned?
      (validate-source-release-artifact! c asset-name)
    ) ; end unless dry-run planned source release artifact
    (define local-sha (if dry-run-planned?
                          "<dry-run: artifact not built>"
                          (sha256-file asset-path)))
    (define-values (owner repo-name)
      (split-github-repo 'upload-source-release! repo)
    ) ; end define-values owner/repo
    (println/flush f"Source release repo: {repo}")
    (println/flush f"Source release tag: {tag}")
    (println/flush f"Source release asset: {asset-name}")
    (println/flush f"Source release sha256: {local-sha}")
    (if (cfg-dry-run? c)
        (println/flush
         (if dry-run-planned?
             f"Would upload source release asset from planned brew output {(clean-path-string asset-path)}"
             f"Would upload source release asset from {(clean-path-string asset-path)}"))
        (upload-source-release-real! owner repo-name tag asset-name asset-path local-sha token-file replace?
                                     #:create? (cfg-create-release? c) #:prerelease? (cfg-prerelease? c))
    ) ; end if dry-run
  ) ; end begin upload-source-release!
) ; end define upload-source-release!

(define (build-source-release! c)
  (list (lambda ()
          (upload-source-release! c)
        ) ; end lambda source release upload
  ) ; end list source release finalizer
) ; end define build-source-release!

(define (upload-apt-release! c)
  (begin
    (define config (apt-release-config c))
    (define repo (hash-ref config 'repo))
    (define tag (hash-ref config 'tag))
    (define asset-name (hash-ref config 'asset-name))
    (define token-file (hash-ref config 'token-file))
    (define replace? (hash-ref config 'replace?))
    (define produced-by-apt? (target-selected? c "apt"))
    (when produced-by-apt?
      (assert-release-asset-matches-producer! 'upload-apt-release!
                                              "apt"
                                              (apt-deb-name c)
                                              asset-name)
    ) ; end when produced by apt
    (define asset-path (build-path (cfg-artifact-dir c) asset-name))
    (define dry-run-planned? (and (cfg-dry-run? c) produced-by-apt?))
    (unless dry-run-planned?
      (validate-apt-release-artifact! c asset-name)
    ) ; end unless dry-run planned apt release artifact
    (define local-sha (if dry-run-planned?
                          "<dry-run: artifact not built>"
                          (sha256-file asset-path)))
    (define-values (owner repo-name)
      (split-github-repo 'upload-apt-release! repo)
    ) ; end define-values owner/repo
    (println/flush f"APT release repo: {repo}")
    (println/flush f"APT release tag: {tag}")
    (println/flush f"APT release asset: {asset-name}")
    (println/flush f"APT release sha256: {local-sha}")
    (if (cfg-dry-run? c)
        (println/flush
         (if dry-run-planned?
             f"Would upload apt release asset from planned apt output {(clean-path-string asset-path)}"
             f"Would upload apt release asset from {(clean-path-string asset-path)}"))
        (upload-github-release-asset-real! 'upload-apt-release!
                                           owner
                                           repo-name
                                           tag
                                           asset-name
                                           asset-path
                                           local-sha
                                           token-file
                                           replace?
                                           "application/vnd.debian.binary-package")
    ) ; end if dry-run
  ) ; end begin upload-apt-release!
) ; end define upload-apt-release!

(define (build-apt-release! c)
  (list (lambda ()
          (upload-apt-release! c)
        ) ; end lambda apt release upload
  ) ; end list apt release finalizer
) ; end define build-apt-release!

(define (brew-ci-work-root c)
  (build-path (cfg-work-dir c) "brew-ci"))

(define (brew-ci-workflows-dir c)
  (build-path (brew-ci-work-root c) ".github" "workflows"))

(define (tap-workflows-dir c)
  (build-path (cfg-homebrew-tap c) ".github" "workflows"))

(define (workflow-path dir name)
  (build-path dir name))

(define (read-brew-ci-config c)
  (begin
    (define path (cfg-brew-ci-config c))
    (assert-nonempty-file 'read-brew-ci-config path)
    (define value
      (call-with-input-file path read)
    ) ; end define value
    (unless (hash? value)
      (raise-user-error 'read-brew-ci-config "~a" f"config must be a hash: {(clean-path-string path)}")
    ) ; end unless hash config
    value
  ) ; end begin read-brew-ci-config
) ; end define read-brew-ci-config

(define (config-ref* config key default)
  (hash-ref config key (lambda () default)))

(define (required-config-string config key)
  (begin
    (define value (hash-ref config key #f))
    (unless (and (string? value) (not (string=? value "")))
      (raise-user-error 'required-config-string "~a" f"missing string config key: {key}")
    ) ; end unless valid string
    value
  ) ; end begin required-config-string
) ; end define required-config-string

(define (required-config-positive-integer config key)
  (begin
    (define value (hash-ref config key #f))
    (unless (exact-positive-integer? value)
      (raise-user-error 'required-config-positive-integer "~a" f"missing positive integer config key: {key}")
    ) ; end unless valid positive integer
    value
  ) ; end begin required-config-positive-integer
) ; end define required-config-positive-integer

(define (runner-ref runner key default)
  (hash-ref runner key (lambda () default)))

(define (assert-runner-list who value)
  (unless (and (list? value) (andmap hash? value))
    (raise-user-error who "runner list must be a list of hash values")
  ) ; end unless runner list
) ; end define assert-runner-list

(define (validate-brew-ci-config! config)
  (begin
    (required-config-string config 'formula)
    (required-config-string config 'artifact-prefix)
    (required-config-positive-integer config 'bottle-rebuild)
    (define bottle-runners (config-ref* config 'bottle-runners '()))
    (define syntax-runners (config-ref* config 'syntax-runners '()))
    (assert-runner-list 'validate-brew-ci-config! bottle-runners)
    (assert-runner-list 'validate-brew-ci-config! syntax-runners)
    (when (null? bottle-runners)
      (raise-user-error 'validate-brew-ci-config! "at least one bottle runner is required")
    ) ; end when no bottle runners
    (for ([runner (in-list (append bottle-runners syntax-runners))])
      (define os (runner-ref runner 'os #f))
      (unless (and (string? os) (not (string=? os "")))
        (raise-user-error 'validate-brew-ci-config! "each runner requires a non-empty os string")
      ) ; end unless runner os
    ) ; end for runner
  ) ; end begin validate-brew-ci-config!
) ; end define validate-brew-ci-config!

(define (workflow-runner-lines runner test-formula?)
  (begin
    (define os (runner-ref runner 'os #f))
    (define container (runner-ref runner 'container #f))
    (string-append
     f"          - os: {os}
            test_formula: {(if test-formula? "true" "false")}
"
     (if container
         f"            container: {container}
"
         "")
    ) ; end string-append runner lines
  ) ; end begin workflow-runner-lines
) ; end define workflow-runner-lines

(define (workflow-bottle-runner-lines runner)
  (begin
    (define os (runner-ref runner 'os #f))
    (define container (runner-ref runner 'container #f))
    (string-append
     f"          - os: {os}
"
     (if container
         f"            container: {container}
"
         "")
    ) ; end string-append bottle runner lines
  ) ; end begin workflow-bottle-runner-lines
) ; end define workflow-bottle-runner-lines

(define (tests-workflow-content c config)
  (begin
    (define formula (required-config-string config 'formula))
    (define artifact-prefix (required-config-string config 'artifact-prefix))
    (define bottle-runners (config-ref* config 'bottle-runners '()))
	    (define syntax-runners (config-ref* config 'syntax-runners '()))
	    (define root-url (cfg-bottle-root-url c))
	    (define tap-name (homebrew-tap-name (cfg-homebrew-tap c)))
	    (define matrix-os "${{ matrix.os }}")
    (define container-expr "${{ matrix.container }}")
    (define token-expr "${{ secrets.GITHUB_TOKEN }}")
    (define test-formula-if "matrix.test_formula")
    (define runner-lines
      (string-append
       (apply string-append (map (lambda (runner) (workflow-runner-lines runner #t)) bottle-runners))
       (apply string-append (map (lambda (runner) (workflow-runner-lines runner #f)) syntax-runners))
      ) ; end string-append runner lines
    ) ; end define runner-lines
    f"{(generated-code-notice "#")}name: brew test-bot

on:
  pull_request:

jobs:
  test-bot:
    strategy:
      fail-fast: false
      matrix:
        include:
{runner-lines}    runs-on: {matrix-os}
    container: {container-expr}
    permissions:
      actions: read
      checks: read
      contents: read
      pull-requests: read
    steps:
      - name: Set up Homebrew
        uses: Homebrew/actions/setup-homebrew@main
        with:
          token: {token-expr}

      - run: brew test-bot --only-cleanup-before

      - run: brew test-bot --only-setup

      - run: brew test-bot --only-tap-syntax --tap={tap-name}

      - run: brew test-bot --only-formulae --testing-formulae={formula} --skip-dependents --root-url={root-url}
        if: {test-formula-if}

      - name: Upload bottles as artifact
        if: {test-formula-if}
        uses: actions/upload-artifact@v6
        with:
          name: {artifact-prefix}_{matrix-os}
          path: |
            *.bottle.json
            *.bottle*.tar.gz
            **/*.bottle.json
            **/*.bottle*.tar.gz
          if-no-files-found: error
"
  ) ; end begin tests-workflow-content
) ; end define tests-workflow-content

(define (publish-workflow-content c config)
  (begin
    (define formula (required-config-string config 'formula))
    (define artifact-prefix (required-config-string config 'artifact-prefix))
    (define bottle-rebuild (required-config-positive-integer config 'bottle-rebuild))
	    (define bottle-runners (config-ref* config 'bottle-runners '()))
	    (define root-url (cfg-bottle-root-url c))
	    (define tap-name (homebrew-tap-name (cfg-homebrew-tap c)))
	    (define release-tag (github-release-tag-from-root-url 'publish-workflow-content root-url))
    (define release-name f"Racket {(cfg-source-version c)} Homebrew bottles")
    (define matrix-os "${{ matrix.os }}")
    (define container-expr "${{ matrix.container }}")
    (define token-expr "${{ secrets.GITHUB_TOKEN }}")
    (define github-repository-expr "${{ github.repository }}")
    (define skip-bottles-if "github.event_name != 'push' || contains(github.event.head_commit.message, '[skip bottles]') == false")
    (define runner-lines
      (apply string-append (map workflow-bottle-runner-lines bottle-runners))
    ) ; end define runner-lines
    (define bottle-json-count "${#bottle_jsons[@]}")
    (define bottle-tarball-count "${#bottle_tarballs[@]}")
    (define bottle-json-array "\"${bottle_jsons[@]}\"")
    (define normalized-bottle-json-array "\"${normalized_bottle_jsons[@]}\"")
    (define bottle-tarball-array "\"${bottle_tarballs[@]}\"")
    f"{(generated-code-notice "#")}name: brew publish bottles

on:
  push:
    branches:
      - main
      - rc
  workflow_dispatch:

jobs:
  build-bottles:
    if: {skip-bottles-if}
    strategy:
      fail-fast: false
      matrix:
        include:
{runner-lines}    runs-on: {matrix-os}
    container: {container-expr}
    permissions:
      actions: read
      contents: read
    steps:
      - name: Set up Homebrew
        uses: Homebrew/actions/setup-homebrew@main
        with:
          token: {token-expr}

      - run: brew test-bot --only-cleanup-before

      - run: brew test-bot --only-setup

      - run: brew test-bot --only-tap-syntax --tap={tap-name}

      - run: brew test-bot --only-formulae --testing-formulae={formula} --skip-dependents --root-url={root-url}

      - name: List bottle files
        shell: bash
        run: |
          set -euo pipefail
          pwd
          find . -maxdepth 3 \\( -name '*.bottle.json' -o -name '*.bottle*.tar.gz' \\) -type f -print | sort

      - name: Upload bottles as artifact
        uses: actions/upload-artifact@v6
        with:
          name: {artifact-prefix}_{matrix-os}
          path: |
            *.bottle.json
            *.bottle*.tar.gz
            **/*.bottle.json
            **/*.bottle*.tar.gz
          if-no-files-found: error

  publish-bottles:
    needs: build-bottles
    if: ({skip-bottles-if}) && github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    permissions:
      actions: read
      contents: write
    steps:
      - name: Set up Homebrew
        uses: Homebrew/actions/setup-homebrew@main
        with:
          token: {token-expr}

      - name: Set up git
        uses: Homebrew/actions/git-user-config@main

      - name: Download bottle artifacts
        uses: actions/download-artifact@v6
        with:
          pattern: {artifact-prefix}_*
          path: bottles
          merge-multiple: true

      - name: Publish bottles and update Formula
        shell: bash
        env:
          GH_TOKEN: {token-expr}
          GH_REPO: {github-repository-expr}
          BOTTLE_ROOT_URL: {root-url}
          RELEASE_TAG: {release-tag}
          RELEASE_NAME: {release-name}
          BOTTLE_REBUILD: {bottle-rebuild}
        run: |
          set -euo pipefail

          mapfile -t bottle_jsons < <(find \"$GITHUB_WORKSPACE/bottles\" -name '*.bottle.json' -type f | sort)
          mapfile -t bottle_tarballs < <(find \"$GITHUB_WORKSPACE/bottles\" -name '*.bottle*.tar.gz' -type f | sort)

          if [ \"{bottle-json-count}\" -eq 0 ]; then
            echo \"No bottle JSON files were produced.\"
            exit 1
          fi

          if [ \"{bottle-tarball-count}\" -eq 0 ]; then
            echo \"No bottle tarballs were produced.\"
            exit 1
          fi

          if [ \"{bottle-json-count}\" -ne \"{bottle-tarball-count}\" ]; then
            echo \"Bottle JSON count does not match bottle tarball count.\"
            printf 'Bottle JSON files:\\n'
            printf '  %s\\n' {bottle-json-array}
            printf 'Bottle tarballs:\\n'
            printf '  %s\\n' {bottle-tarball-array}
            exit 1
          fi

          if ! gh release view \"$RELEASE_TAG\" >/dev/null 2>&1; then
            gh release create \"$RELEASE_TAG\" --title \"$RELEASE_NAME\" --notes \"Generated Homebrew bottle artifacts for {formula} {(cfg-formula-version c)}.\"
          fi

          release_asset_dir=\"${{RUNNER_TEMP:-$GITHUB_WORKSPACE}}/bottle-release-assets\"
          normalized_json_dir=\"${{RUNNER_TEMP:-$GITHUB_WORKSPACE}}/normalized-bottle-json\"
          rm -rf \"$release_asset_dir\"
          rm -rf \"$normalized_json_dir\"
          mkdir -p \"$release_asset_dir\"
          mkdir -p \"$normalized_json_dir\"
          release_assets=()
          normalized_bottle_jsons=()
          declare -A tarballs_by_basename

          normalize_bottle_json() {{
            ruby -rjson -e '
              desired = Integer(ENV.fetch(\"BOTTLE_REBUILD\"), 10)
              abort \"BOTTLE_REBUILD must be positive\" unless desired.positive?

              input_path = ARGV.fetch(0)
              output_path = ARGV.fetch(1)
              data = JSON.parse(File.read(input_path))

              data.each_value do |formula|
                formula.fetch(\"bottle\")[\"rebuild\"] = desired
              end

              File.write(output_path, JSON.pretty_generate(data))
            ' \"$1\" \"$2\"
          }}

          for bottle_tarball in \"${{bottle_tarballs[@]}}\"; do
            bottle_basename=\"${{bottle_tarball##*/}}\"

            if [ -n \"${{tarballs_by_basename[$bottle_basename]:-}}\" ]; then
              echo \"Duplicate bottle tarball basename: $bottle_basename\"
              exit 1
            fi

            tarballs_by_basename[\"$bottle_basename\"]=\"$bottle_tarball\"
          done

          for bottle_json in \"${{bottle_jsons[@]}}\"; do
            normalized_json=\"$normalized_json_dir/${{bottle_json##*/}}\"
            normalize_bottle_json \"$bottle_json\" \"$normalized_json\"
            normalized_bottle_jsons+=(\"$normalized_json\")
          done

          extract_bottle_metadata() {{
            ruby -rjson -ruri -e '
              desired = ENV.fetch(\"BOTTLE_REBUILD\")

              def normalize_bottle_asset_name(name, desired)
                replacement = \".bottle.\" + desired + \".tar.gz\"
                unless name.match?(/\\.bottle(?:\\.\\d+)?\\.tar\\.gz\\z/)
                  abort \"not a Homebrew bottle tarball name: \" + name
                end

                name.sub(/\\.bottle(?:\\.\\d+)?\\.tar\\.gz\\z/, replacement)
              end

              path = ARGV.fetch(0)
              JSON.parse(File.read(path)).each_value do |formula|
                formula.fetch(\"bottle\").fetch(\"tags\").each_value do |tag|
                  local_filename = tag.fetch(\"local_filename\")
                  url_filename = tag.fetch(\"filename\")
                  sha256 = tag.fetch(\"sha256\")
                  release_asset_name =
                    normalize_bottle_asset_name(URI.decode_www_form_component(url_filename), desired)

                  if local_filename.empty? || release_asset_name.empty? || sha256.empty?
                    abort \"bottle JSON contains empty filename or sha256: #{{path}}\"
                  end

                  puts [local_filename, release_asset_name, sha256].join(\"\\t\")
                end
              end
            ' \"$1\"
          }}

          for bottle_json in \"${{normalized_bottle_jsons[@]}}\"; do
            while IFS=$'\\t' read -r local_filename release_asset_name expected_sha256; do
              case \"$local_filename\" in
                \"\"|*/*)
                  echo \"Invalid bottle local_filename in metadata: $local_filename\"
                  exit 1
                  ;;
              esac

              case \"$release_asset_name\" in
                \"\"|*/*)
                  echo \"Invalid bottle release asset filename in metadata: $release_asset_name\"
                  exit 1
                  ;;
              esac

              bottle_tarball=\"${{tarballs_by_basename[$local_filename]:-}}\"
              if [ -z \"$bottle_tarball\" ]; then
                echo \"Bottle metadata references missing local tarball: $local_filename\"
                exit 1
              fi

              actual_sha256=\"$(ruby -rdigest -e 'puts Digest::SHA256.file(ARGV.fetch(0)).hexdigest' \"$bottle_tarball\")\"
              if [ \"$actual_sha256\" != \"$expected_sha256\" ]; then
                echo \"Bottle tarball sha256 does not match metadata: $local_filename\"
                exit 1
              fi

              release_asset_path=\"$release_asset_dir/$release_asset_name\"
              if [ -e \"$release_asset_path\" ]; then
                echo \"Duplicate release asset filename from Homebrew metadata: $release_asset_name\"
                exit 1
              fi

              cp \"$bottle_tarball\" \"$release_asset_path\"
              release_assets+=(\"$release_asset_path\")
              printf 'Release asset: %s -> %s\\n' \"$local_filename\" \"$release_asset_name\"
            done < <(extract_bottle_metadata \"$bottle_json\")
          done

          if [ \"${{#release_assets[@]}}\" -ne \"{bottle-tarball-count}\" ]; then
            echo \"Release asset count does not match bottle tarball count.\"
            exit 1
          fi

          cd \"$(brew --repository \"$GITHUB_REPOSITORY\")\"
          brew bottle --merge --write --no-commit --root-url=\"$BOTTLE_ROOT_URL\" {normalized-bottle-json-array}
          ruby <<'RUBY'
            path = \"Formula/{formula}.rb\"
            desired = ENV.fetch(\"BOTTLE_REBUILD\")
            rebuild_line = File.readlines(path).find do |line|
              line.match?(/^\\s*rebuild\\s+/)
            end

            unless rebuild_line && rebuild_line.split.fetch(1, nil) == desired
              abort \"Formula bottle rebuild did not stay at \" + desired
            end
          RUBY

          gh release upload \"$RELEASE_TAG\" \"${{release_assets[@]}}\" --clobber

          if git diff --quiet -- Formula/racket@9.rb; then
            echo \"Formula bottle block is already current.\"
            exit 0
          fi

          git add Formula/racket@9.rb
          git commit -F - <<'COMMIT_MESSAGE'
          (BUILD \"Update racket@9 bottles\"

          ((CI \"brew publish bottles\" update-bottle-metadata)
           \"[skip bottles]\"
           \"[skip ci]\")
          \"Update Homebrew bottle metadata.\"
          )
          COMMIT_MESSAGE
          git push origin HEAD:main
"
  ) ; end begin publish-workflow-content
) ; end define publish-workflow-content

(define (validate-yaml! c path)
  (begin
    (assert-nonempty-file 'validate-yaml! path)
    (capture! 'validate-yaml!
              (cfg-ruby-bin c)
              (list "-e" "require 'yaml'; ARGV.each { |path| YAML.load_file(path) }" (clean-path-string path)))
    (void)
  ) ; end begin validate-yaml!
) ; end define validate-yaml!

(define (validate-tests-workflow! c config path)
  (begin
    (validate-yaml! c path)
    (define content (file->string path))
    (define formula (required-config-string config 'formula))
    (for ([needle (in-list (list "name: brew test-bot"
                                 generated-code-notice-marker
                                 "pull_request:"
                                 f"--testing-formulae={formula}"
                                 f"--root-url={(cfg-bottle-root-url c)}"
                                 "test_formula: true"
                                 "if: matrix.test_formula"
                                 "actions/upload-artifact@v6"
                                 "*.bottle*.tar.gz"
                                 "if-no-files-found: error"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-tests-workflow! "~a" f"tests workflow missing: {needle}")
      ) ; end unless tests workflow needle
    ) ; end for needle
  ) ; end begin validate-tests-workflow!
) ; end define validate-tests-workflow!

(define (validate-publish-workflow! c config path)
  (begin
    (validate-yaml! c path)
    (define content (file->string path))
    (define formula (required-config-string config 'formula))
    (for ([needle (in-list (list "name: brew publish bottles"
                                 generated-code-notice-marker
                                 "push:"
                                 "workflow_dispatch:"
                                 "build-bottles:"
                                 "      - rc\n"
                                 "&& github.ref == 'refs/heads/main'"
                                 "publish-bottles:"
                                 "BOTTLE_REBUILD:"
                                 "normalize_bottle_json"
                                 "normalized_bottle_jsons"
                                 f"--testing-formulae={formula}"
                                 f"--root-url={(cfg-bottle-root-url c)}"
                                 "actions/download-artifact@v6"
                                 "GH_REPO:"
                                 "gh release upload"
                                 "brew bottle --merge --write --no-commit"
                                 "[skip bottles]"
                                 "[skip ci]"
                                 "contents: write"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-publish-workflow! "~a" f"publish workflow missing: {needle}")
      ) ; end unless publish workflow needle
    ) ; end for needle
    (assert-jobs-gated-to-main! 'validate-publish-workflow! content '("publish-bottles"))
  ) ; end begin validate-publish-workflow!
) ; end define validate-publish-workflow!

(define (generated-workflow-paths c)
  (values (workflow-path (brew-ci-workflows-dir c) "tests.yml")
          (workflow-path (brew-ci-workflows-dir c) "publish.yml")))

(define (tap-workflow-paths c)
  (values (workflow-path (tap-workflows-dir c) "tests.yml")
          (workflow-path (tap-workflows-dir c) "publish.yml")))

(define (runner->dry-run-text runner)
  (begin
    (define os (runner-ref runner 'os #f))
    (define container (runner-ref runner 'container #f))
    (if container
        f"{os} in {container}"
        os)
  ) ; end begin runner->dry-run-text
) ; end define runner->dry-run-text

(define (print-runner-dry-run-plan! label runners)
  (begin
    (println/flush f"Would configure {label} runner count: {(number->string (length runners))}")
    (for ([runner (in-list runners)])
      (println/flush f"  - {(runner->dry-run-text runner)}")
    ) ; end for runner
  ) ; end begin print-runner-dry-run-plan!
) ; end define print-runner-dry-run-plan!

(define (print-brew-ci-dry-run-plan! c config)
  (begin
    (define bottle-runners (config-ref* config 'bottle-runners '()))
    (define syntax-runners (config-ref* config 'syntax-runners '()))
    (define-values (generated-tests generated-publish)
      (generated-workflow-paths c)
    ) ; end define-values generated workflow paths
    (define-values (tap-tests tap-publish)
      (tap-workflow-paths c)
    ) ; end define-values tap workflow paths
    (println/flush f"Would read brew CI config: {(clean-path-string (cfg-brew-ci-config c))}")
    (println/flush f"Would generate brew CI workflow: {(clean-path-string generated-tests)}")
    (println/flush f"Would generate brew CI workflow: {(clean-path-string generated-publish)}")
    (println/flush f"Would install brew CI workflow: {(clean-path-string tap-tests)}")
    (println/flush f"Would install brew CI workflow: {(clean-path-string tap-publish)}")
    (println/flush f"Would validate brew CI workflow YAML with: {(cfg-ruby-bin c)}")
    (print-runner-dry-run-plan! "bottle" bottle-runners)
    (print-runner-dry-run-plan! "syntax" syntax-runners)
  ) ; end begin print-brew-ci-dry-run-plan!
) ; end define print-brew-ci-dry-run-plan!

(define (prepare-brew-ci-workflows! c config)
  (begin
    (assert-homebrew-tap! c)
    (assert-executable 'prepare-brew-ci-workflows! (cfg-ruby-bin c))
    (reset-managed-dir! 'prepare-brew-ci-workflows! (brew-ci-work-root c))
    (make-directory* (brew-ci-workflows-dir c))
    (define-values (tests-path publish-path)
      (generated-workflow-paths c)
    ) ; end define-values generated workflow paths
    (write-text-file! tests-path (tests-workflow-content c config))
    (write-text-file! publish-path (publish-workflow-content c config))
    (validate-tests-workflow! c config tests-path)
    (validate-publish-workflow! c config publish-path)
    (values tests-path publish-path)
  ) ; end begin prepare-brew-ci-workflows!
) ; end define prepare-brew-ci-workflows!

(define (replace-file-atomically! who src dest)
  (begin
    (assert-nonempty-file who src)
    (make-directory* (path-only dest))
    (assert-writable-directory who (path-only dest))
    (define temp (make-temporary-file f".{(path-basename dest)}.tmp~a" #f (path-only dest)))
    (copy-file src temp #t)
    (rename-file-or-directory temp dest #t)
  ) ; end begin replace-file-atomically!
) ; end define replace-file-atomically!

(define (install-brew-ci-workflows! c config tests-path publish-path)
  (begin
    (assert-homebrew-tap! c)
    (define-values (tap-tests tap-publish)
      (tap-workflow-paths c)
    ) ; end define-values tap workflow paths
    (replace-file-atomically! 'install-brew-ci-workflows! tests-path tap-tests)
    (replace-file-atomically! 'install-brew-ci-workflows! publish-path tap-publish)
    (validate-tests-workflow! c config tap-tests)
    (validate-publish-workflow! c config tap-publish)
    (println/flush f"Installed brew CI workflow: {(clean-path-string tap-tests)}")
    (println/flush f"Installed brew CI workflow: {(clean-path-string tap-publish)}")
  ) ; end begin install-brew-ci-workflows!
) ; end define install-brew-ci-workflows!

(define (build-brew-ci! c)
  (begin
    (define config (read-brew-ci-config c))
    (validate-brew-ci-config! config)
    (if (cfg-dry-run? c)
        (begin
          (assert-homebrew-tap! c)
          (print-brew-ci-dry-run-plan! c config)
          '()
        ) ; end begin dry-run brew-ci plan
        (let-values ([(tests-path publish-path) (prepare-brew-ci-workflows! c config)])
          (list (lambda ()
                  (install-brew-ci-workflows! c config tests-path publish-path)
                ) ; end lambda install brew-ci workflows
          ) ; end list brew-ci finalizer
        ) ; end let-values generated workflow paths
    ) ; end if dry-run
  ) ; end begin build-brew-ci!
) ; end define build-brew-ci!

(define (default-jobs)
  (number->string (max 1 (processor-count))))

(define (make-config)
  (define target-args '())
  (define racket-root-arg #f)
  (define make-dir-arg #f)
  (define package-config-arg #f)
  (define formula-version-arg #f)
  (define package-name-arg "racket9")
  (define release-arg "1")
  (define prefix-arg "/usr")
  (define artifact-dir-arg "artifacts")
  (define work-dir-arg ".build")
  (define stage-dir-arg #f)
  (define install-root-arg #f)
  (define jobs-arg (default-jobs))
  (define skip-build? #f)
  (define keep-work? #f)
  (define dry-run? #f)
  (define make-bin-arg "make")
  (define tar-bin-arg "tar")
  (define dpkg-deb-bin-arg "dpkg-deb")
  (define ar-bin-arg "ar")
  (define xz-bin-arg "xz")
  (define deb-backend-arg "auto")
  (define rpmbuild-bin-arg "rpmbuild")
  (define rpm-bin-arg "rpm")
  (define createrepo-bin-arg "createrepo_c")
  (define deb-arch-arg #f)
  (define rpm-system-arg #f)
  (define rpm-release-arg #f)
  (define rpm-arch-arg #f)
  (define maintainer-arg "Cutie Deng <cutiedeng@users.noreply.github.com>")
  (define summary-arg "Racket programming language")
  (define license-arg "MIT OR Apache-2.0")
  (define url-arg "https://racket-lang.org/")
  (define bottle-root-url-arg #f)
  (define homebrew-tap-arg #f)
  (define formula-arg #f)
  (define update-formula? #t)
  (define formula-build-mode-arg "incremental")
  (define brew-ci-config-arg #f)
  (define source-release-config-arg #f)
  (define source-release-repo-arg #f)
  (define source-release-tag-arg #f)
  (define source-release-asset-arg #f)
  (define source-release-token-file-arg #f)
  (define apt-release-config-arg #f)
  (define apt-release-repo-arg #f)
  (define apt-release-tag-arg #f)
  (define apt-release-asset-arg #f)
  (define apt-release-token-file-arg #f)
  (define deb-repo-config-arg #f)
  (define deb-ci-config-arg #f)
  (define rpm-repo-config-arg #f)
  (define rpm-ci-config-arg #f)
  (define windows-ci-config-arg #f)
  (define rpm-repo-root-arg #f)
  (define rpm-repo-id-arg #f)
  (define rpm-repo-name-arg #f)
  (define rpm-repo-baseurl-arg #f)
  (define rpm-repo-enabled-arg 'unset)
  (define rpm-repo-gpgcheck-arg 'unset)
  (define replace-release-asset-arg 'unset)
  (define release-token-env-arg #f)
  (define release-tag-arg #f)
  (define release-config-arg #f)
  (define release-plan-out-arg #f)
  (define release-ci-root-arg #f)
  (define notify-root-arg #f)
  (define create-release? #f)
  (define prerelease? #f)
  (define deb-repo-root-arg #f)
  (define windows-repo-root-arg #f)
  (define ruby-bin-arg "ruby")
  (define with-docs? #f)
  (define brew-package-args '())
  (define make-args '())
  (command-line
   #:program "package-racket.rkt"
   #:once-each
   [("--racket-root") path "Racket checkout root (default: current directory)"
                      (set! racket-root-arg path)]
   [("--make-dir") path "Directory that contains the unix-style make target (default: --racket-root)"
                  (set! make-dir-arg path)]
   [("--package-config") path "Package metadata config with formula-version (default: ./package-config.rktd)"
                         (set! package-config-arg path)]
   [("--formula-version") version "Override package-manager formula-version from package-config.rktd"
                          (set! formula-version-arg version)]
   [("--version") version "Compatibility alias for --formula-version"
                (set! formula-version-arg version)]
   [("--package-name") name "Package name (default: racket9)"
                      (set! package-name-arg name)]
   [("--release") release "Debian package release value (default: 1)"
                 (set! release-arg release)]
   [("--prefix") path "Install prefix inside the package (default: /usr)"
                (set! prefix-arg path)]
   [("--artifact-dir" "--output-dir") path "Directory for package artifacts (default: ./artifacts)"
                                        (set! artifact-dir-arg path)]
   [("--work-dir") path "Directory for generated package metadata (default: ./.build)"
                  (set! work-dir-arg path)]
   [("--stage-dir") path "Directory for brew source staging (default: --work-dir/stage)"
                  (set! stage-dir-arg path)]
   [("--install-root") path "Filesystem root staged by make unix-style (default: --work-dir/install-root)"
                     (set! install-root-arg path)]
   [("--jobs") jobs "Parallel setup jobs passed as JOBS=... (default: processor count)"
              (set! jobs-arg jobs)]
   [("--skip-build") "For install-root targets, package an existing --install-root instead of running make unix-style"
                    (set! skip-build? #t)]
   [("--keep-work") "Keep generated working directories after success"
                  (set! keep-work? #t)]
   [("--dry-run") "Print commands and resolved paths without writing package artifacts"
                (set! dry-run? #t)]
   [("--make-bin") path "make executable (default: make)"
                 (set! make-bin-arg path)]
   [("--tar-bin") path "tar executable for archive validation and assembly (default: tar)"
                (set! tar-bin-arg path)]
   [("--dpkg-deb-bin") path "dpkg-deb executable (default: dpkg-deb)"
                     (set! dpkg-deb-bin-arg path)]
   [("--ar-bin") path "ar executable for .deb fallback assembly (default: ar)"
               (set! ar-bin-arg path)]
   [("--xz-bin") path "xz executable for .deb fallback assembly (default: xz)"
               (set! xz-bin-arg path)]
   [("--deb-backend") backend "Debian backend: auto, dpkg-deb, or ar (default: auto)"
                    (set! deb-backend-arg backend)]
   [("--rpmbuild-bin") path "rpmbuild executable (default: rpmbuild)"
                    (set! rpmbuild-bin-arg path)]
   [("--rpm-bin") path "rpm executable for package validation (default: rpm)"
                (set! rpm-bin-arg path)]
   [("--createrepo-bin") path "createrepo_c executable for RPM repo metadata (default: createrepo_c)"
                         (set! createrepo-bin-arg path)]
   [("--deb-arch") arch "Debian architecture (default: amd64)"
                  (set! deb-arch-arg arch)]
   [("--rpm-system") system "RPM target system: el9, fc40, fc41, fc43, fc44, openeuler2203, or openeuler2403. Required for RPM targets"
                     (set! rpm-system-arg system)]
   [("--rpm-release") release "RPM release base before .rpm-system, for example 1. Required for RPM targets"
                     (set! rpm-release-arg release)]
   [("--rpm-arch") arch "RPM target architecture: x86_64, amd64, x64, aarch64, or arm64. Required for RPM targets"
                  (set! rpm-arch-arg arch)]
   [("--maintainer") value "Debian Maintainer field"
                    (set! maintainer-arg value)]
   [("--summary") value "Package summary"
                (set! summary-arg value)]
   [("--license") value "RPM license field"
                (set! license-arg value)]
   [("--url") value "Package URL/Homepage"
            (set! url-arg value)]
   [("--bottle-root-url") url "Required for brew and brew-ci; bottle release root URL"
                         (set! bottle-root-url-arg url)]
   [("--homebrew-tap") path "Required for brew and brew-ci; Homebrew tap root"
                      (set! homebrew-tap-arg path)]
   [("--formula") path "Homebrew formula to update (derived from --homebrew-tap when omitted)"
                (set! formula-arg path)]
   [("--no-update-formula") "Do not update the Homebrew formula"
                          (set! update-formula? #f)]
   [("--formula-build-mode") mode "Formula build mode: incremental or full (default: incremental)"
                             (set! formula-build-mode-arg mode)]
   [("--brew-ci-config") path "Package-racket source config for generated tap workflows (default: ./brew-ci-config.rktd)"
                       (set! brew-ci-config-arg path)]
   [("--source-release-config") path "Config for uploading the source release asset (default: ./source-release-config.rktd)"
                              (set! source-release-config-arg path)]
   [("--github-repo") repo "Override source release GitHub repo, OWNER/REPO"
                    (set! source-release-repo-arg repo)]
   [("--github-release-tag") tag "Override source release tag"
                            (set! source-release-tag-arg tag)]
   [("--github-asset-name") name "Override source release asset name"
                          (set! source-release-asset-arg name)]
   [("--github-token-file") path "Override token file read as one Racket string datum"
                           (set! source-release-token-file-arg path)]
   [("--apt-release-config") path "Config for uploading the apt .deb release asset (default: ./apt-release-config.rktd)"
                            (set! apt-release-config-arg path)]
   [("--apt-github-repo") repo "Override apt release GitHub repo, OWNER/REPO"
                         (set! apt-release-repo-arg repo)]
   [("--apt-github-release-tag") tag "Override apt release tag"
                                 (set! apt-release-tag-arg tag)]
   [("--apt-github-asset-name") name "Override apt release asset name"
                               (set! apt-release-asset-arg name)]
   [("--apt-github-token-file") path "Override apt token file read as one Racket string datum"
                              (set! apt-release-token-file-arg path)]
   [("--deb-repo-config") path "Config for generating/updating the deb-racket build-script repository (default: ./deb-repo-config.rktd)"
			  (set! deb-repo-config-arg path)]
   [("--deb-ci-config") path "Config for generated deb-racket GitHub Actions workflow (default: ./deb-ci-config.rktd)"
		       (set! deb-ci-config-arg path)]
   [("--rpm-repo-config") path "Config for generating/updating the RPM repository (default: ./rpm-repo-config.rktd)"
			  (set! rpm-repo-config-arg path)]
   [("--rpm-ci-config") path "Config for generated rpm-racket GitHub Actions workflow (default: ./rpm-ci-config.rktd)"
		       (set! rpm-ci-config-arg path)]
   [("--windows-ci-config") path "Config for generated Windows portable GitHub Actions workflow (default: ./windows-ci-config.rktd)"
			    (set! windows-ci-config-arg path)]
   [("--rpm-repo-root") path "Override RPM repository root from config"
		       (set! rpm-repo-root-arg path)]
   [("--rpm-repo-id") value "Override RPM repository id from config"
                     (set! rpm-repo-id-arg value)]
   [("--rpm-repo-name") value "Override RPM repository display name from config"
                       (set! rpm-repo-name-arg value)]
   [("--rpm-repo-baseurl") value "Override RPM repository baseurl from config"
                          (set! rpm-repo-baseurl-arg value)]
   [("--rpm-repo-disabled") "Write enabled=0 in the generated .repo file"
                            (set! rpm-repo-enabled-arg #f)]
   [("--rpm-repo-gpgcheck") "Write gpgcheck=1 in the generated .repo file"
                            (set! rpm-repo-gpgcheck-arg #t)]
   [("--no-rpm-repo-gpgcheck") "Write gpgcheck=0 in the generated .repo file"
                               (set! rpm-repo-gpgcheck-arg #f)]
   [("--replace-release-asset") "Delete an existing differing GitHub release asset before uploading"
                              (set! replace-release-asset-arg #t)]
   [("--no-replace-release-asset") "Refuse to replace an existing differing GitHub release asset"
                                 (set! replace-release-asset-arg #f)]
   [("--token-env") name "Read the GitHub token for release uploads from this environment variable instead of a token file (CI)"
                   (set! release-token-env-arg name)]
   [("--http-client") name "HTTP transport for the GitHub API: racket (net/url, default) or curl (CI with a bootstrap Racket)"
                     (unless (member name http-client-names)
                       (raise-user-error 'main "~a" f"--http-client must be racket or curl: {name}")
                     ) ; end unless known client
                     (current-http-client (string->symbol name))]
   [("--release-tag") tag "Release tag for --target release-plan: release-X.Y.Z, release-X.Y.Z-rcN, or pkg-X.Y.Z.N"
                     (set! release-tag-arg tag)]
   [("--release-config") path "Repositories, runner and secret names for the release workflow (default: ./release-config.rktd)"
                        (set! release-config-arg path)]
   [("--release-plan-out") path "Write the release plan as one Racket hash datum to this file"
                          (set! release-plan-out-arg path)]
   [("--release-ci-root") path "Repository root that receives the generated release workflow (default: this repository)"
                         (set! release-ci-root-arg path)]
   [("--notify-root") path "Racket repository root that receives the generated notify-packaging workflow (release-ci)"
                     (set! notify-root-arg path)]
   [("--create-release") "Create the GitHub release for the tag when it does not exist yet (release uploads)"
                        (set! create-release? #t)]
   [("--prerelease") "Mark a release created by --create-release as a prerelease"
                   (set! prerelease? #t)]
   [("--deb-repo-root") path "Override the deb-racket repository root from deb-repo-config"
                       (set! deb-repo-root-arg path)]
   [("--windows-repo-root") path "Override the win-racket repository root from windows-ci-config"
                           (set! windows-repo-root-arg path)]
   [("--ruby-bin") path "Ruby executable for YAML validation (default: ruby)"
                  (set! ruby-bin-arg path)]
   [("--within-docs" "--with-docs") "Include raco docs support and the core documentation runtime package group in the Homebrew source archive"
                                   (set! with-docs? #t)]
   #:multi
   [("--target") target "Packaging target: brew, brew-ci, source-release, apt, apt-release, deb-spec, deb-ci, rpm, rpm-spec, rpm-ci, rpm-repo, windows-portable-ci, or all. May be repeated."
		(set! target-args (append target-args (list target)))]
   [("--brew-package") name "Extra package to include in the Homebrew source archive"
                     (set! brew-package-args (append brew-package-args (list name)))]
   [("--make-arg") arg "Extra VAR=VALUE argument passed to make unix-style. May be repeated."
                 (set! make-args (append make-args (list arg)))]
   #:args ()
   (void)
  ) ; end command-line
  (define targets (normalize-targets target-args))
  (define racket-root (complete-path* (or racket-root-arg (current-directory))))
  (define make-dir (complete-path* (or make-dir-arg racket-root)))
  (define artifact-dir (complete-path* artifact-dir-arg))
  (define work-dir (complete-path* work-dir-arg))
  (define stage-dir (complete-path* (or stage-dir-arg (build-path work-dir "stage"))))
  (define install-root (complete-path* (or install-root-arg (build-path work-dir "install-root"))))
  (define package-config (complete-path* (or package-config-arg (build-path script-dir "package-config.rktd"))))
  (when (and (needs-homebrew-tap? targets) (not homebrew-tap-arg))
    (raise-user-error 'main "--homebrew-tap is required when --target includes brew or brew-ci")
  ) ; end when missing homebrew tap
  (when (and (needs-bottle-root-url? targets) (not bottle-root-url-arg))
    (raise-user-error 'main "--bottle-root-url is required when --target includes brew or brew-ci")
  ) ; end when missing bottle root url
  (assert-formula-build-mode formula-build-mode-arg)
  (define homebrew-tap (and homebrew-tap-arg (complete-path* homebrew-tap-arg)))
  (define formula
    (cond
      [formula-arg
       (complete-path* formula-arg)]
      [homebrew-tap
       (complete-path* (build-path homebrew-tap "Formula" "racket@9.rb"))]
      [else
       #f]
    ) ; end cond formula path
  ) ; end define formula
  (define brew-ci-config (complete-path* (or brew-ci-config-arg (build-path script-dir "brew-ci-config.rktd"))))
  (define source-release-config
    (complete-path* (or source-release-config-arg (build-path script-dir "source-release-config.rktd"))))
  (define apt-release-config
    (complete-path* (or apt-release-config-arg (build-path script-dir "apt-release-config.rktd"))))
  (define release-config
    (complete-path* (or release-config-arg (build-path script-dir "release-config.rktd"))))
  (define release-plan-out (and release-plan-out-arg (complete-path* release-plan-out-arg)))
  (define release-ci-root (complete-path* (or release-ci-root-arg script-dir)))
  (define notify-root (and notify-root-arg (complete-path* notify-root-arg)))
  (define deb-repo-config
    (complete-path* (or deb-repo-config-arg (build-path script-dir "deb-repo-config.rktd"))))
  (define deb-ci-config
    (complete-path* (or deb-ci-config-arg (build-path script-dir "deb-ci-config.rktd"))))
  (define rpm-repo-config
    (complete-path* (or rpm-repo-config-arg (build-path script-dir "rpm-repo-config.rktd"))))
  (define rpm-ci-config
    (complete-path* (or rpm-ci-config-arg (build-path script-dir "rpm-ci-config.rktd"))))
  (define windows-ci-config
    (complete-path* (or windows-ci-config-arg (build-path script-dir "windows-ci-config.rktd"))))
  (assert-prefix prefix-arg)
  (when (needs-racket-root? targets)
    (assert-racket-root racket-root)
  ) ; end when needs racket root
  (define source-version
    (cond
      [(needs-racket-root? targets)
       (assert-version-string 'main 'source-version (read-racket-version racket-root))]
      [else
       (read-package-source-version package-config)]
    ) ; end cond source version
  ) ; end define source-version
  (when (needs-racket-root? targets)
    (define configured-source-version (read-package-source-version package-config))
    (unless (string=? configured-source-version source-version)
      (raise-user-error 'main "~a"
                        f"package-config source-version {configured-source-version} does not match racket-root source version {source-version}")
    ) ; end unless configured source version matches checkout
  ) ; end when compare source version
  (define formula-version
    (assert-version-string
     'main
     'formula-version
     (or formula-version-arg
         (read-package-formula-version package-config)))
  ) ; end define formula-version
  (when bottle-root-url-arg
    (assert-bottle-root-url bottle-root-url-arg)
  ) ; end when bottle root url provided
  (define-values (deb-repo-root/config deb-system deb-release deb-config-arch)
    (if (needs-deb-repo-config? targets)
        (read-deb-repo-config-values deb-repo-config)
        (values #f #f #f #f))
  ) ; end define-values deb repo config
  (define deb-repo-root
    (if deb-repo-root-arg (complete-path* deb-repo-root-arg) deb-repo-root/config))
  (define deb-arch
    (cond
      [deb-arch-arg
       (normalize-deb-arch deb-arch-arg)]
      [deb-config-arch
       deb-config-arch]
      [else
       "amd64"]
    ) ; end cond deb arch
  ) ; end define deb-arch
  (define-values (rpm-repo-root rpm-repo-id rpm-repo-name rpm-repo-baseurl
                                rpm-repo-enabled? rpm-repo-gpgcheck?)
    (if (needs-rpm-repo-config? targets)
        (read-rpm-repo-config-values rpm-repo-config
                                     rpm-repo-root-arg
                                     rpm-repo-id-arg
                                     rpm-repo-name-arg
                                     rpm-repo-baseurl-arg
                                     rpm-repo-enabled-arg
                                     rpm-repo-gpgcheck-arg)
        (values #f #f #f #f #t #f))
  ) ; end define-values rpm repo config
  (define-values (windows-repo-root/config)
    (if (needs-windows-ci-config? targets)
        (read-windows-ci-config-values windows-ci-config)
        (values #f))
  ) ; end define-values windows ci config
  (define windows-repo-root
    (if windows-repo-root-arg (complete-path* windows-repo-root-arg) windows-repo-root/config))
  (define rpm-system
    (cond
      [(needs-rpm-target? targets)
       (unless rpm-system-arg
	         (raise-user-error 'main "--rpm-system is required when --target includes rpm, rpm-spec, or rpm-repo")
       ) ; end unless missing rpm system
       (assert-rpm-system rpm-system-arg)]
      [rpm-system-arg
       (assert-rpm-system rpm-system-arg)]
      [else #f]
    ) ; end cond rpm system
  ) ; end define rpm-system
  (define rpm-release
    (cond
      [(needs-rpm-target? targets)
       (unless rpm-release-arg
	         (raise-user-error 'main "--rpm-release is required when --target includes rpm, rpm-spec, or rpm-repo")
       ) ; end unless missing rpm release
       (assert-rpm-release rpm-release-arg)]
      [rpm-release-arg
       (assert-rpm-release rpm-release-arg)]
      [else #f]
    ) ; end cond rpm release
  ) ; end define rpm-release
  (define rpm-arch
    (cond
      [(needs-rpm-target? targets)
       (unless rpm-arch-arg
	         (raise-user-error 'main "--rpm-arch is required when --target includes rpm, rpm-spec, or rpm-repo")
       ) ; end unless missing rpm arch
       (normalize-rpm-arch rpm-arch-arg)]
      [rpm-arch-arg
       (normalize-rpm-arch rpm-arch-arg)]
      [else #f]
    ) ; end cond rpm arch
  ) ; end define rpm-arch
  (cfg targets
       racket-root
       make-dir
       package-config
       source-version
       formula-version
       package-name-arg
       release-arg
       prefix-arg
       artifact-dir
       work-dir
       stage-dir
       install-root
       jobs-arg
       skip-build?
       keep-work?
       dry-run?
       make-bin-arg
       tar-bin-arg
       dpkg-deb-bin-arg
       ar-bin-arg
       xz-bin-arg
       deb-backend-arg
       rpmbuild-bin-arg
       rpm-bin-arg
       createrepo-bin-arg
       deb-arch
       rpm-system
       rpm-release
       rpm-arch
       maintainer-arg
       summary-arg
       license-arg
       url-arg
       bottle-root-url-arg
       homebrew-tap
       formula
       update-formula?
       formula-build-mode-arg
       brew-ci-config
       source-release-config
       source-release-repo-arg
       source-release-tag-arg
       source-release-asset-arg
       source-release-token-file-arg
       apt-release-config
       apt-release-repo-arg
	       apt-release-tag-arg
	       apt-release-asset-arg
	       apt-release-token-file-arg
	       deb-repo-config
	       deb-ci-config
	       rpm-repo-config
	       rpm-ci-config
	       windows-ci-config
	       deb-repo-root
	       deb-system
	       deb-release
	       rpm-repo-root
	       windows-repo-root
	       rpm-repo-id
       rpm-repo-name
       rpm-repo-baseurl
       rpm-repo-enabled?
       rpm-repo-gpgcheck?
       replace-release-asset-arg
       release-token-env-arg
       release-tag-arg
       release-config
       release-plan-out
       release-ci-root
       notify-root
       create-release?
       prerelease?
       ruby-bin-arg
       with-docs?
       brew-package-args
       make-args
  ) ; end cfg
) ; end define make-config

(define (needs-install-root? targets)
  (member "apt" targets string=?))

(define (print-config c)
  (println/flush f"Targets: {(string-join (cfg-targets c) ", ")}")
  (println/flush f"Package config: {(clean-path-string (cfg-package-config c))}")
  (println/flush f"Formula/package version: {(cfg-formula-version c)}")
  (when (needs-racket-root? (cfg-targets c))
    (println/flush f"Racket root: {(clean-path-string (cfg-racket-root c))}")
    (println/flush f"Racket source version: {(cfg-source-version c)}")
  ) ; end when needs racket root
  (println/flush f"Artifact dir: {(clean-path-string (cfg-artifact-dir c))}")
  (println/flush f"Work dir: {(clean-path-string (cfg-work-dir c))}")
  (when (needs-install-root? (cfg-targets c))
    (println/flush f"Install root: {(clean-path-string (cfg-install-root c))}")
    (println/flush f"Prefix: {(cfg-prefix c)}")
  ) ; end when install-root target
  (when (or (member "rpm-spec" (cfg-targets c) string=?)
            (member "rpm" (cfg-targets c) string=?)
            (member "rpm-repo" (cfg-targets c) string=?))
    (println/flush f"RPM target arch: {(cfg-rpm-arch c)}")
    (println/flush f"RPM target system: {(cfg-rpm-system c)}")
    (println/flush f"RPM package version: {(rpm-version c)}")
    (println/flush f"RPM package release base: {(cfg-rpm-release c)}")
    (println/flush f"RPM package release (cached/default): {(rpm-release c "cached")}")
    (println/flush f"RPM package release (postinstall/optional): {(rpm-release c "postinstall")}")
    (println/flush f"RPM package prefix: {(cfg-prefix c)}")
  ) ; end when rpm target or repo target
  (when (needs-deb-repo-config? (cfg-targets c))
    (println/flush f"DEB repo config: {(clean-path-string (cfg-deb-repo-config c))}")
    (println/flush f"DEB repo root: {(clean-path-string (cfg-deb-repo-root c))}")
    (println/flush f"DEB target arch: {(cfg-deb-arch c)}")
    (println/flush f"DEB target system: {(cfg-deb-system c)}")
    (println/flush f"DEB package version (cached/default): {(deb-package-version c (cfg-deb-release c) (cfg-deb-system c) "cached")}")
    (println/flush f"DEB package version (postinstall/optional): {(deb-package-version c (cfg-deb-release c) (cfg-deb-system c) "postinstall")}")
    (println/flush f"DEB package release base: {(cfg-deb-release c)}")
  ) ; end when deb repo config target
  (when (needs-rpm-repo-config? (cfg-targets c))
    (println/flush f"RPM repo config: {(clean-path-string (cfg-rpm-repo-config c))}")
    (println/flush f"RPM repo root: {(clean-path-string (cfg-rpm-repo-root c))}")
  ) ; end when rpm repo target
  (when (needs-rpm-ci-config? (cfg-targets c))
    (println/flush f"RPM CI config: {(clean-path-string (cfg-rpm-ci-config c))}")
  ) ; end when rpm ci target
  (when (needs-deb-ci-config? (cfg-targets c))
    (println/flush f"DEB CI config: {(clean-path-string (cfg-deb-ci-config c))}")
  ) ; end when deb ci target
  (when (needs-windows-ci-config? (cfg-targets c))
    (println/flush f"Windows CI config: {(clean-path-string (cfg-windows-ci-config c))}")
    (println/flush f"Windows CI repo root: {(clean-path-string (cfg-windows-repo-root c))}")
  ) ; end when windows ci target
  (when (cfg-bottle-root-url c)
    (println/flush f"Bottle root URL: {(cfg-bottle-root-url c)}")
  ) ; end when bottle root url
  (when (member "brew" (cfg-targets c) string=?)
    (println/flush f"Formula build mode: {(cfg-formula-build-mode c)}")
    (println/flush f"Brew docs: {(if (cfg-with-docs? c) "enabled" "disabled")}")
  ) ; end when brew target
  (when (member "source-release" (cfg-targets c) string=?)
    (println/flush f"Source release config: {(clean-path-string (cfg-source-release-config c))}")
  ) ; end when source release target
  (when (or (member "release-plan" (cfg-targets c) string=?)
            (member "release-ci" (cfg-targets c) string=?))
    (println/flush f"Release config: {(clean-path-string (cfg-release-config c))}")
  ) ; end when release targets
  (when (member "apt-release" (cfg-targets c) string=?)
    (println/flush f"APT release config: {(clean-path-string (cfg-apt-release-config c))}")
  ) ; end when apt release target
) ; end define print-config

;; ---------------------------------------------------------------------------
;; release-plan: derive every version-bearing config value from one tag
;;
;;   release-X.Y.Z      a source release: source-version X.Y.Z, release 1
;;   release-X.Y.Z-rcN  a release candidate: same values; downstream builds
;;                      on the `rc` branches and publishes nothing
;;   pkg-X.Y.Z.N        packaging-only: the archive of release-X.Y.Z, release N
;;
;; The `release-` namespace is this fork's own; upstream Racket tags are
;; `vX.Y` / `vX.Y.Z.W`, and a `v*` trigger could catch those if they are
;; ever pushed to the fork, so `v*` tags are rejected here.
;;
;; The release number N is what the configs call deb-release, rpm-release
;; and bottle-rebuild, and the last component of formula-version. The
;; target rewrites the config files in place with regexps that keep their
;; formatting, then reads them back and checks the values.

(struct release-plan (tag kind source-version release formula-version
                      source-release-tag rpm-release-tag bottle-root-url source-asset)
  #:transparent)

(define (parse-release-tag who tag)
  (begin
    (define m-source (regexp-match #px"^release-(\\d+\\.\\d+\\.\\d+)$" tag))
    (define m-rc (regexp-match #px"^release-(\\d+\\.\\d+\\.\\d+)-rc(\\d+)$" tag))
    (define m-pkg (regexp-match #px"^pkg-(\\d+\\.\\d+\\.\\d+)\\.([1-9]\\d*)$" tag))
    (cond
      [m-source (values 'source (cadr m-source) "1")]
      [m-rc (values 'rc (cadr m-rc) "1")]
      [m-pkg (values 'pkg (cadr m-pkg) (caddr m-pkg))]
      [else
       (raise-user-error who "~a"
                         f"unrecognized release tag (expected release-X.Y.Z, release-X.Y.Z-rcN, or pkg-X.Y.Z.N; upstream-style v* tags are not release triggers): {tag}")]
    ) ; end cond tag shape
  ) ; end begin parse-release-tag
) ; end define parse-release-tag

(define (read-release-config c)
  (read-rktd-hash 'release-config (cfg-release-config c)))

(define (make-release-plan c)
  (begin
    (define tag (cfg-release-tag c))
    (unless tag
      (raise-user-error 'release-plan "--release-tag is required for --target release-plan")
    ) ; end unless tag
    (define-values (kind source release) (parse-release-tag 'release-plan tag))
    (define release-config (read-release-config c))
    (define bottle-root-base
      (config-required-string 'release-config release-config 'bottle-root-base))
    ;; the GitHub release that holds the source archive, which is also the
    ;; Racket ref to build from: the tag itself for a source release and a
    ;; candidate (a candidate's archive must not live under the final tag,
    ;; which does not exist yet), the final tag for a packaging-only release
    (define source-release-tag (if (eq? kind 'pkg) f"release-{source}" tag))
    (release-plan tag
                  kind
                  source
                  release
                  f"{source}.{release}"
                  source-release-tag
                  f"release-{source}-r{release}"
                  f"{bottle-root-base}/{source-release-tag}"
                  f"racket-minimal-{source}-src.tgz")
  ) ; end begin make-release-plan
) ; end define make-release-plan

(define (quoted-pair-edit key value)
  ;; rewrite `(key . "...")` keeping everything else
  (list (symbol->string key)
        (pregexp f"\\({(regexp-quote (symbol->string key))} \\. \"[^\"]*\"\\)")
        f"({(symbol->string key)} . \"{value}\")"
        1))

(define (number-pair-edit key value)
  (list (symbol->string key)
        (pregexp f"\\({(regexp-quote (symbol->string key))} \\. [0-9]+\\)")
        f"({(symbol->string key)} . {value})"
        1))

(define (release-plan-edits c plan)
  ;; -> list of (path . edits), each edit = (label regexp replacement min-count)
  (begin
    (define source (release-plan-source-version plan))
    (define release (release-plan-release plan))
    (list
     (cons (cfg-package-config c)
           (list (quoted-pair-edit 'source-version source)
                 (quoted-pair-edit 'formula-version (release-plan-formula-version plan))))
     (cons (cfg-source-release-config c)
           (list (quoted-pair-edit 'source-release-tag (release-plan-source-release-tag plan))))
     (cons (cfg-apt-release-config c)
           (list (quoted-pair-edit 'apt-release-tag (release-plan-source-release-tag plan))))
     (cons (cfg-deb-repo-config c)
           (list (quoted-pair-edit 'deb-release release)))
     (cons (cfg-deb-ci-config c)
           (list (quoted-pair-edit 'release-tag (release-plan-source-release-tag plan))
                 (quoted-pair-edit 'release-name f"Racket {source} DEB packages")
                 (quoted-pair-edit 'deb-release release)))
     (cons (cfg-rpm-ci-config c)
           (list (quoted-pair-edit 'release-tag (release-plan-rpm-release-tag plan))
                 (quoted-pair-edit 'release-name f"Racket {source} RPM packages R{release}")
                 (quoted-pair-edit 'rpm-release release)))
     (cons (cfg-windows-ci-config c)
           (list (quoted-pair-edit 'release-tag (release-plan-source-release-tag plan))
                 (quoted-pair-edit 'release-name f"Racket {source} Windows portable")))
     (cons (cfg-brew-ci-config c)
           (list (number-pair-edit 'bottle-rebuild release))))
  ) ; end begin release-plan-edits
) ; end define release-plan-edits

(define (apply-config-edits! who path edits)
  ;; -> #t when the file changed
  (begin
    (assert-nonempty-file who path)
    (define original (file->string path))
    (define updated
      (for/fold ([content original]) ([edit (in-list edits)])
        (define label (first edit))
        (define rx (second edit))
        (define replacement (third edit))
        (define min-count (fourth edit))
        (define count (length (regexp-match* rx content)))
        (when (< count min-count)
          (raise-user-error who "~a"
                            f"expected at least {min-count} occurrence(s) of {label} in {(clean-path-string path)}, found {count}")
        ) ; end when too few matches
        (regexp-replace* rx content (regexp-replace-quote replacement))
      ) ; end for/fold edits
    ) ; end define updated
    (define changed? (not (string=? original updated)))
    (when changed?
      (write-text-file! path updated)
    ) ; end when changed
    changed?
  ) ; end begin apply-config-edits!
) ; end define apply-config-edits!

(define (verify-release-plan-configs! c plan)
  ;; read every rewritten file back as data and compare with the plan
  (begin
    (define who 'release-plan)
    (define (expect path key expected)
      (define actual (hash-ref (read-rktd-hash who path) key #f))
      (unless (equal? actual expected)
        (raise-user-error who "~a"
                          f"after rewriting, {key} in {(clean-path-string path)} is {(format "~s" actual)}, expected {(format "~s" expected)}")
      ) ; end unless value matches
    ) ; end define expect
    (define (expect-targets path key expected)
      (for ([target (in-list (hash-ref (read-rktd-hash who path) 'targets '()))])
        (unless (equal? (hash-ref target key #f) expected)
          (raise-user-error who "~a"
                            f"after rewriting, a target in {(clean-path-string path)} has {key} {(format "~s" (hash-ref target key #f))}, expected {(format "~s" expected)}")
        ) ; end unless target value matches
      ) ; end for targets
    ) ; end define expect-targets
    (define source (release-plan-source-version plan))
    (define release (release-plan-release plan))
    (expect (cfg-package-config c) 'source-version source)
    (expect (cfg-package-config c) 'formula-version (release-plan-formula-version plan))
    (expect (cfg-source-release-config c) 'source-release-tag (release-plan-source-release-tag plan))
    (expect (cfg-apt-release-config c) 'apt-release-tag (release-plan-source-release-tag plan))
    (expect (cfg-deb-repo-config c) 'deb-release release)
    (expect (cfg-deb-ci-config c) 'release-tag (release-plan-source-release-tag plan))
    (expect-targets (cfg-deb-ci-config c) 'deb-release release)
    (expect (cfg-rpm-ci-config c) 'release-tag (release-plan-rpm-release-tag plan))
    (expect-targets (cfg-rpm-ci-config c) 'rpm-release release)
    (expect (cfg-windows-ci-config c) 'release-tag (release-plan-source-release-tag plan))
    (expect (cfg-brew-ci-config c) 'bottle-rebuild (string->number release))
  ) ; end begin verify-release-plan-configs!
) ; end define verify-release-plan-configs!

(define (release-plan->hash plan)
  (hash 'tag (release-plan-tag plan)
        'kind (release-plan-kind plan)
        'source-version (release-plan-source-version plan)
        'release (release-plan-release plan)
        'formula-version (release-plan-formula-version plan)
        'source-release-tag (release-plan-source-release-tag plan)
        'rpm-release-tag (release-plan-rpm-release-tag plan)
        'bottle-root-url (release-plan-bottle-root-url plan)
        'source-asset (release-plan-source-asset plan)))

(define (print-release-plan! plan)
  (begin
    (println/flush f"Release tag: {(release-plan-tag plan)} ({(release-plan-kind plan)})")
    (println/flush f"Release source version: {(release-plan-source-version plan)}")
    (println/flush f"Release number: {(release-plan-release plan)}")
    (println/flush f"Release formula version: {(release-plan-formula-version plan)}")
    (println/flush f"Release source tag: {(release-plan-source-release-tag plan)}")
    (println/flush f"Release RPM tag: {(release-plan-rpm-release-tag plan)}")
    (println/flush f"Release bottle root URL: {(release-plan-bottle-root-url plan)}")
    (println/flush f"Release source asset: {(release-plan-source-asset plan)}")
  ) ; end begin print-release-plan!
) ; end define print-release-plan!

(define (write-release-plan-out! c plan)
  (when (cfg-release-plan-out c)
    (define path (cfg-release-plan-out c))
    (define dir (path-only path))
    (when dir
      (make-directory* dir)
    ) ; end when plan-out directory
    (write-text-file! path (format "~s\n" (release-plan->hash plan)))
    (println/flush f"Wrote release plan: {(clean-path-string path)}")
  ) ; end when plan-out
) ; end define write-release-plan-out!

(define (build-release-plan! c)
  (begin
    (define plan (make-release-plan c))
    (print-release-plan! plan)
    (define edits (release-plan-edits c plan))
    (cond
      [(cfg-dry-run? c)
       (for ([entry (in-list edits)])
         (println/flush f"Would rewrite {(clean-path-string (car entry))}: {(string-join (map first (cdr entry)) ", ")}")
       ) ; end for dry-run entries
       (when (cfg-release-plan-out c)
         (println/flush f"Would write release plan: {(clean-path-string (cfg-release-plan-out c))}")
       ) ; end when dry-run plan-out
      ]
      [else
       (for ([entry (in-list edits)])
         (define changed? (apply-config-edits! 'release-plan (car entry) (cdr entry)))
         (println/flush f"{(if changed? "Rewrote" "Unchanged")} {(clean-path-string (car entry))}")
       ) ; end for entries
       (verify-release-plan-configs! c plan)
       (write-release-plan-out! c plan)
      ]
    ) ; end cond dry-run
  ) ; end begin build-release-plan!
) ; end define build-release-plan!

(module+ test
  (define-values (k1 s1 r1) (parse-release-tag 'test "release-9.3.12"))
  (check-equal? (list k1 s1 r1) '(source "9.3.12" "1"))
  (define-values (k2 s2 r2) (parse-release-tag 'test "release-9.3.12-rc3"))
  (check-equal? (list k2 s2 r2) '(rc "9.3.12" "1"))
  (define-values (k3 s3 r3) (parse-release-tag 'test "pkg-9.3.12.4"))
  (check-equal? (list k3 s3 r3) '(pkg "9.3.12" "4"))
  (for ([bad (in-list '("9.3.12" "v9.3" "v9.3.12" "v9.3.12.1" "pkg-9.3.12.0" "release-9.3.12-rc" "release-1" "release-9.3"))])
    (check-exn exn:fail:user? (lambda () (parse-release-tag 'test bad)))
  ) ; end for bad tags
) ; end module+ test release-plan


;; ---------------------------------------------------------------------------
;; release-ci: the tag-driven release workflow
;;
;; Two generated files: `.github/workflows/release.yml` in this repository
;; (plan the release from a tag, build the source archive and Formula,
;; upload the archive, regenerate and push the downstream repositories)
;; and `.github/workflows/notify-packaging.yml` in the Racket checkout
;; (a tag push sends a repository_dispatch here). Repositories, runner,
;; bootstrap formula and secret names come from `release-config.rktd`.

(define generated-release-ci-notice-marker
  "GENERATED RELEASE WORKFLOW - DO NOT EDIT; regenerate with package-racket --target release-ci.")

(define (generated-release-ci-notice comment-prefix)
  f"{comment-prefix} {generated-release-ci-notice-marker}
{comment-prefix} Source of truth: {(generated-source-root)}

")

(define (release-ci-workflows-dir c)
  (build-path (cfg-release-ci-root c) ".github" "workflows"))

(define (release-ci-workflow-path c)
  (build-path (release-ci-workflows-dir c) "release.yml"))

(define (notify-workflow-path c)
  (begin
    (unless (cfg-notify-root c)
      (raise-user-error 'release-ci "--notify-root (the Racket repository root) is required for --target release-ci")
    ) ; end unless notify root
    (build-path (cfg-notify-root c) ".github" "workflows" "notify-packaging.yml")
  ) ; end begin notify-workflow-path
) ; end define notify-workflow-path

(define (release-config-string config key)
  (config-required-string 'release-config config key))

(define (validate-release-config! config)
  (for ([key (in-list '(racket-repo package-repo tap-repo deb-repo rpm-repo windows-repo
                        bottle-root-base bootstrap-formula runner
                        push-token-secret dispatch-token-secret dispatch-event
                        pb-repo pb-commit bootstrap-tap-commit))])
    (release-config-string config key)
  ) ; end for required keys
  (release-config-windows? config)
) ; end define validate-release-config!

;; Whether a release also regenerates and pushes the win-racket
;; repository. Optional; an absent key means #t. Set to #f to release
;; the other platforms while Windows packaging is on hold.
(define (release-config-windows? config)
  (begin
    (define v (hash-ref config 'windows-release #t))
    (unless (boolean? v)
      (raise-user-error 'release-config "~a" f"windows-release must be #t or #f: {v}")
    ) ; end unless boolean
    v
  ) ; end begin release-config-windows?
) ; end define release-config-windows?

(define (release-ci-workflow-content c config)
  (begin
    (define runner (release-config-string config 'runner))
    (define bootstrap (release-config-string config 'bootstrap-formula))
    (define racket-repo (release-config-string config 'racket-repo))
    (define tap-repo (release-config-string config 'tap-repo))
    (define bootstrap-tap-commit (release-config-string config 'bootstrap-tap-commit))
    (unless (regexp-match? #px"^[0-9a-f]{40}$" bootstrap-tap-commit)
      (raise-user-error 'release-ci "~a" f"bootstrap-tap-commit must be a full 40-hex commit id: {bootstrap-tap-commit}")
    ) ; end unless bootstrap tap commit shape
    (define pb-repo (release-config-string config 'pb-repo))
    (define pb-commit (release-config-string config 'pb-commit))
    (unless (regexp-match? #px"^[0-9a-f]{40}$" pb-commit)
      (raise-user-error 'release-ci "~a" f"pb-commit must be a full 40-hex commit id: {pb-commit}")
    ) ; end unless pb commit shape
    ;; brew-ci derives the tap name (`owner/name`) from the checkout path
    ;; `<owner>/homebrew-<name>`, so the tap is checked out under that
    ;; layout rather than a flat `tap/` directory.
    (define tap-path
      (match (string-split tap-repo "/")
        [(list owner repo) f"{(string-downcase owner)}/{repo}"]
        [_ (raise-user-error 'release-ci "~a" f"tap-repo must be owner/repo: {tap-repo}")]
      ) ; end match tap repo
    ) ; end define tap-path
    ;; `brew tap` name: owner lower-cased, `homebrew-` prefix dropped
    (define tap-short
      (match (string-split tap-repo "/")
        [(list owner repo)
         f"{(string-downcase owner)}/{(if (string-prefix? repo "homebrew-") (substring repo 9) repo)}"]
      ) ; end match tap short name
    ) ; end define tap-short
    ;; Bootstrap Racket from the tap at a pinned commit: the tap head is
    ;; rewritten by this very workflow, and a head whose formula has no
    ;; bottle yet (or points at a broken archive, as release-9.3.12 did)
    ;; would make the bootstrap build from source or fail outright.
    (define install-bootstrap
      (string-append
       "set -euo pipefail\n"
       f"          brew tap {tap-short} https://github.com/{tap-repo}\n"
       f"          repo=\"$(brew --repo {tap-short})\"\n"
       f"          git -C \"$repo\" fetch -q origin {bootstrap-tap-commit}\n"
       f"          git -C \"$repo\" checkout -q {bootstrap-tap-commit}\n"
       f"          echo \"bootstrap tap at $(git -C \"$repo\" rev-parse HEAD)\"\n"
       f"          HOMEBREW_NO_AUTO_UPDATE=1 brew install {bootstrap}"))
    (define deb-repo (release-config-string config 'deb-repo))
    (define rpm-repo (release-config-string config 'rpm-repo))
    (define windows-repo (release-config-string config 'windows-repo))
    (define push-secret (release-config-string config 'push-token-secret))
    (define dispatch-event (release-config-string config 'dispatch-event))
    ;; GitHub expressions are kept out of the template text so that the
    ;; braces are never read as interpolation
    (define push-token f"${{{{ secrets.{push-secret} }}}}")
    (define payload-tag "${{ github.event.client_payload.tag }}")
    (define input-tag "${{ inputs.tag }}")
    (define steps-tag "${{ steps.tag.outputs.tag }}")
    (define out-tag "${{ steps.plan.outputs.tag }}")
    (define out-kind "${{ steps.plan.outputs.kind }}")
    (define out-source-tag "${{ steps.plan.outputs.source_release_tag }}")
    (define out-bottle "${{ steps.plan.outputs.bottle_root_url }}")
    (define out-formula "${{ steps.plan.outputs.formula_version }}")
    (define out-release "${{ steps.plan.outputs.release }}")
    (define needs-tag "${{ needs.plan.outputs.tag }}")
    (define needs-kind "${{ needs.plan.outputs.kind }}")
    (define needs-source-tag "${{ needs.plan.outputs.source_release_tag }}")
    (define needs-bottle "${{ needs.plan.outputs.bottle_root_url }}")
    (define needs-formula "${{ needs.plan.outputs.formula_version }}")
    (define needs-release "${{ needs.plan.outputs.release }}")
    (define plan-not-rc "steps.plan.outputs.kind != 'rc'")
    (define export-plan
      "racket -e '(define plan (call-with-input-file \".build/release-plan.rktd\" read)) (for ([key (in-list (quote (tag kind source-version release formula-version source-release-tag rpm-release-tag bottle-root-url source-asset)))]) (printf \"~a=~a\\n\" (regexp-replace* #rx\"-\" (symbol->string key) \"_\") (hash-ref plan key)))' >> \"$GITHUB_OUTPUT\"")
    (define plan-commit-printf
      "printf '(BUILD \"release-plan: %s\"\\n\\n()\\n\"Config values derived from the tag %s by the release workflow.\\n\\nModified:\\n%s\\n\")\\n' \"$TAG\" \"$TAG\" \"$files\" > .git/release-commit-msg")
    ;; win-racket pieces of the release job; empty when windows-release is #f
    (define windows? (release-config-windows? config))
    (define windows-checkout
      (if windows?
          (string-append "      - name: Checkout win-racket\n"
                         "        uses: actions/checkout@v6\n"
                         "        with:\n"
                         "          repository: " windows-repo "\n"
                         "          path: win-racket\n"
                         "          token: " push-token "\n"
                         "\n")
          ""))
    (define windows-target (if windows? " --target windows-portable-ci" ""))
    (define windows-root-arg
      (if windows? "            --windows-repo-root ../win-racket \\\n" ""))
    (define windows-dir (if windows? " win-racket" ""))
    (define downstream-commit-printf
      "printf '(BUILD \"release %s: regenerated outputs\"\\n\\n()\\n\"Generated by the release workflow of package-racket for %s.\\n\\nModified:\\n%s\\n\")\\n' \"$TAG\" \"$TAG\" \"$files\" > \"$dir/.git/release-commit-msg\"")
    f"{(generated-release-ci-notice "#")}name: release packages

on:
  repository_dispatch:
    types:
      - {dispatch-event}
  workflow_dispatch:
    inputs:
      tag:
        description: 'Release tag: release-X.Y.Z (source release), release-X.Y.Z-rcN (candidate: downstream builds on rc branches, nothing published), pkg-X.Y.Z.N (packaging only)'
        required: true
        type: string
  push:
    tags:
      - 'pkg-*'

permissions:
  contents: write

concurrency:
  group: release-packages
  cancel-in-progress: false

jobs:
  plan:
    name: plan
    runs-on: {runner}
    outputs:
      tag: {out-tag}
      kind: {out-kind}
      source_release_tag: {out-source-tag}
      bottle_root_url: {out-bottle}
      formula_version: {out-formula}
      release: {out-release}
    steps:
      # Plain runner with Linuxbrew: inside the ghcr.io/homebrew/brew
      # container the runner's temp directory is root-owned, so a checkout
      # before setup-homebrew cannot write its state, while a checkout after
      # it sends two Authorization headers (setup-homebrew's global git
      # credential header plus its own) and GitHub answers HTTP 400.
      - name: Checkout package-racket
        uses: actions/checkout@v6
        with:
          ref: main
          path: package-racket

      - name: Set up Homebrew
        uses: Homebrew/actions/setup-homebrew@main

      - name: Resolve the release tag
        id: tag
        shell: bash
        run: |
          set -euo pipefail
          tag=\"{payload-tag}\"
          if [ -z \"$tag\" ]; then tag=\"{input-tag}\"; fi
          if [ -z \"$tag\" ]; then tag=\"$GITHUB_REF_NAME\"; fi
          echo \"release tag: $tag\"
          echo \"tag=$tag\" >> \"$GITHUB_OUTPUT\"

      - name: Install Racket
        shell: bash
        run: |
          {install-bootstrap}

      - name: Plan the release
        id: plan
        shell: bash
        working-directory: package-racket
        env:
          TAG: {steps-tag}
        run: |
          set -euo pipefail
          racket package-racket.rkt --target release-plan --release-tag \"$TAG\" --release-plan-out .build/release-plan.rktd --artifact-dir artifacts
          {export-plan}

      - name: Commit the planned configuration
        if: {plan-not-rc}
        shell: bash
        working-directory: package-racket
        env:
          TAG: {steps-tag}
        run: |
          set -euo pipefail
          git config --global --unset-all http.https://github.com/.extraheader || true
          git config user.name \"package-racket release\"
          git config user.email \"package-racket@users.noreply.github.com\"
          git add -- '*.rktd'
          if git diff --cached --quiet; then
            echo \"configuration already matches $TAG\"
            exit 0
          fi
          files=\"$(git diff --cached --name-only | sed 's/^/- /')\"
          {plan-commit-printf}
          git commit -F .git/release-commit-msg
          git push origin HEAD:main

  release:
    name: release
    needs: plan
    runs-on: {runner}
    env:
      TAG: {needs-tag}
      KIND: {needs-kind}
      SOURCE_TAG: {needs-source-tag}
      BOTTLE_ROOT_URL: {needs-bottle}
      FORMULA_VERSION: {needs-formula}
      RELEASE: {needs-release}
    steps:
      - name: Checkout package-racket
        uses: actions/checkout@v6
        with:
          ref: main
          path: package-racket

      - name: Checkout the Racket source at the release tag
        uses: actions/checkout@v6
        with:
          repository: {racket-repo}
          ref: {needs-source-tag}
          path: racket-src
          fetch-depth: 1

      # The pb boot files are not in the Racket repository (make pb-fetch
      # clones racket/pb).  Pinned to one commit so the archive is the
      # same bytes on every run of the same tag.
      - name: Fetch the pb boot files
        shell: bash
        run: |
          set -euo pipefail
          dir=racket-src/racket/src/ChezScheme/boot/pb
          git init -q \"$dir\"
          git -C \"$dir\" remote add origin {pb-repo}
          git -C \"$dir\" fetch -q --depth 1 origin {pb-commit}
          git -C \"$dir\" checkout -q FETCH_HEAD
          test -f \"$dir/petite.boot\" && test -f \"$dir/scheme.boot\"
          echo \"pb boot files at $(git -C \"$dir\" rev-parse HEAD)\"

      - name: Checkout the Homebrew tap
        uses: actions/checkout@v6
        with:
          repository: {tap-repo}
          path: {tap-path}
          token: {push-token}

      - name: Checkout deb-racket
        uses: actions/checkout@v6
        with:
          repository: {deb-repo}
          path: deb-racket
          token: {push-token}

      - name: Checkout rpm-racket
        uses: actions/checkout@v6
        with:
          repository: {rpm-repo}
          path: rpm-racket
          token: {push-token}

{windows-checkout}      - name: Set up Homebrew
        uses: Homebrew/actions/setup-homebrew@main

      - name: Install Racket and ruby
        shell: bash
        run: |
          {install-bootstrap} ruby

      - name: Apply the release plan to this checkout
        shell: bash
        working-directory: package-racket
        run: |
          set -euo pipefail
          racket package-racket.rkt --target release-plan --release-tag \"$TAG\" --artifact-dir artifacts
          git status --short -- '*.rktd'

      - name: Build the source archive and the Formula
        shell: bash
        working-directory: package-racket
        env:
          PACKAGING_PUSH_TOKEN: {push-token}
        run: |
          set -euo pipefail
          targets=\"--target brew\"
          if [ \"$KIND\" != \"pkg\" ]; then targets=\"$targets --target source-release\"; fi
          prerelease=\"\"
          if [ \"$KIND\" = \"rc\" ]; then prerelease=\"--prerelease\"; fi
          racket package-racket.rkt $targets $prerelease \\
            --formula-build-mode full \\
            --racket-root ../racket-src \\
            --homebrew-tap ../{tap-path} \\
            --bottle-root-url \"$BOTTLE_ROOT_URL\" \\
            --artifact-dir artifacts \\
            --token-env PACKAGING_PUSH_TOKEN \\
            --http-client curl \\
            --create-release \\
            --replace-release-asset

      # rc tags regenerate too: the downstream repositories build and test
      # the candidate from their `rc` branch and publish only from `main`
      - name: Regenerate the downstream repositories
        shell: bash
        working-directory: package-racket
        run: |
          set -euo pipefail
          # rpm-spec validates the scaffold against one representative
          # system/arch; the per-system matrix itself comes from
          # rpm-ci-config.rktd, whose rpm-release the plan already rewrote.
          racket package-racket.rkt \\
            --target brew-ci --target deb-spec --target deb-ci --target rpm-spec --target rpm-ci{windows-target} \\
            --prefix /usr \\
            --racket-root ../racket-src \\
            --homebrew-tap ../{tap-path} \\
            --bottle-root-url \"$BOTTLE_ROOT_URL\" \\
            --deb-repo-root ../deb-racket \\
            --rpm-repo-root ../rpm-racket \\
            --rpm-system el9 \\
            --rpm-release \"$RELEASE\" \\
            --rpm-arch x86_64 \\
{windows-root-arg}            --artifact-dir artifacts

      - name: Push the downstream repositories
        shell: bash
        run: |
          set -euo pipefail
          # a candidate goes to the `rc` branch (replacing the previous one),
          # everything else to `main`
          branch=main
          push_flags=()
          if [ \"$KIND\" = rc ]; then branch=rc; push_flags=(--force); fi
          git config --global --unset-all http.https://github.com/.extraheader || true
          git config --global user.name \"package-racket release\"
          git config --global user.email \"package-racket@users.noreply.github.com\"
          for dir in {tap-path} deb-racket rpm-racket{windows-dir}; do
            git -C \"$dir\" add -A
            if git -C \"$dir\" diff --cached --quiet; then
              echo \"$dir: no changes\"
              continue
            fi
            files=\"$(git -C \"$dir\" diff --cached --name-only | sed 's/^/- /')\"
            {downstream-commit-printf}
            git -C \"$dir\" commit -F .git/release-commit-msg
            git -C \"$dir\" push \"${{push_flags[@]}}\" origin \"HEAD:$branch\"
            echo \"$dir: pushed to $branch\"
          done

      - name: Upload release artifacts
        uses: actions/upload-artifact@v6
        with:
          name: release-{needs-tag}
          path: |
            package-racket/artifacts/*
            {tap-path}/Formula/*.rb
          if-no-files-found: error
"
  ) ; end begin release-ci-workflow-content
) ; end define release-ci-workflow-content

(define (notify-workflow-content c config)
  (begin
    (define package-repo (release-config-string config 'package-repo))
    (define dispatch-event (release-config-string config 'dispatch-event))
    (define dispatch-secret (release-config-string config 'dispatch-token-secret))
    (define runner (release-config-string config 'runner))
    (define token-expr f"${{{{ secrets.{dispatch-secret} }}}}")
    (define ref-name "${{ github.ref_name }}")
    f"{(generated-release-ci-notice "#")}name: notify packaging

on:
  push:
    tags:
      - 'release-*'

permissions:
  contents: read

jobs:
  dispatch:
    name: dispatch to package-racket
    runs-on: {runner}
    steps:
      - name: Send the tag to package-racket
        shell: bash
        env:
          GH_TOKEN: {token-expr}
          TAG: {ref-name}
        run: |
          set -euo pipefail
          gh api \"repos/{package-repo}/dispatches\" -f event_type={dispatch-event} -F \"client_payload[tag]=$TAG\"
          echo \"dispatched {dispatch-event} for $TAG to {package-repo}\"
"
  ) ; end begin notify-workflow-content
) ; end define notify-workflow-content

(define (assert-release-ci-workflow-replaceable! who path)
  (when (file-exists? path)
    (unless (string-contains? (file->string path) generated-release-ci-notice-marker)
      (raise-user-error who "~a"
                        f"refusing to overwrite workflow without generated marker: {(clean-path-string path)}")
    ) ; end unless marker present
  ) ; end when file exists
) ; end define assert-release-ci-workflow-replaceable!

(define (validate-release-ci-workflow! c config path)
  (begin
    (validate-yaml! c path)
    (define content (file->string path))
    (define windows? (release-config-windows? config))
    ;; With windows-release #f no part of the workflow may touch win-racket
    (unless windows?
      (for ([needle (in-list (list "win-racket"
                                   "windows-portable-ci"
                                   (release-config-string config 'windows-repo)))])
        (when (string-contains? content needle)
          (raise-user-error 'validate-release-ci-workflow! "~a"
                            f"windows-release is #f but the release workflow contains: {needle}")
        ) ; end when needle present
      ) ; end for windows needles
    ) ; end unless windows
    (for ([needle (in-list (list* "name: release packages"
                                 "repository_dispatch:"
                                 (release-config-string config 'dispatch-event)
                                 (release-config-string config 'bootstrap-formula)
                                 (release-config-string config 'racket-repo)
                                 (release-config-string config 'tap-repo)
                                 (release-config-string config 'deb-repo)
                                 (release-config-string config 'rpm-repo)
                                 (append
                                  (if windows?
                                      (list (release-config-string config 'windows-repo)
                                            "--target windows-portable-ci")
                                      '())
                                  (list
                                 (release-config-string config 'push-token-secret)
                                 "--target release-plan"
                                 "--target source-release"
                                 "--token-env PACKAGING_PUSH_TOKEN"
                                 "--http-client curl"
                                 "--rpm-release \"$RELEASE\""
                                 "ChezScheme/boot/pb"
                                 "HOMEBREW_NO_AUTO_UPDATE=1 brew install"
                                 "--create-release"
                                 "origin \"HEAD:$branch\""
                                 "if [ \"$KIND\" = rc ]; then branch=rc; push_flags=(--force); fi"))))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-release-ci-workflow! "~a"
                          f"generated release workflow is missing required content: {needle}")
      ) ; end unless needle present
    ) ; end for needles
  ) ; end begin validate-release-ci-workflow!
) ; end define validate-release-ci-workflow!

(define (validate-notify-workflow! c config path)
  (begin
    (validate-yaml! c path)
    (define content (file->string path))
    (for ([needle (in-list (list "name: notify packaging"
                                 (release-config-string config 'package-repo)
                                 (release-config-string config 'dispatch-event)
                                 (release-config-string config 'dispatch-token-secret)
                                 "gh api"))])
      (unless (string-contains? content needle)
        (raise-user-error 'validate-notify-workflow! "~a"
                          f"generated notify workflow is missing required content: {needle}")
      ) ; end unless needle present
    ) ; end for needles
  ) ; end begin validate-notify-workflow!
) ; end define validate-notify-workflow!

(define (build-release-ci! c)
  (begin
    (define config (read-release-config c))
    (validate-release-config! config)
    (define release-path (release-ci-workflow-path c))
    (define notify-path (notify-workflow-path c))
    (cond
      [(cfg-dry-run? c)
       (println/flush f"Would read release config: {(clean-path-string (cfg-release-config c))}")
       (println/flush f"Would generate release workflow: {(clean-path-string release-path)}")
       (println/flush f"Would generate notify workflow: {(clean-path-string notify-path)}")
       (println/flush f"Would validate workflow YAML with: {(cfg-ruby-bin c)}")]
      [else
       (assert-executable 'build-release-ci! (cfg-ruby-bin c))
       (assert-release-ci-workflow-replaceable! 'build-release-ci! release-path)
       (assert-release-ci-workflow-replaceable! 'build-release-ci! notify-path)
       (make-directory* (release-ci-workflows-dir c))
       (make-directory* (build-path (cfg-notify-root c) ".github" "workflows"))
       (write-text-file! release-path (release-ci-workflow-content c config))
       (write-text-file! notify-path (notify-workflow-content c config))
       (validate-release-ci-workflow! c config release-path)
       (validate-notify-workflow! c config notify-path)
       (println/flush f"Generated release workflow: {(clean-path-string release-path)}")
       (println/flush f"Generated notify workflow: {(clean-path-string notify-path)}")]
    ) ; end cond dry-run
  ) ; end begin build-release-ci!
) ; end define build-release-ci!


(define (main)
  (define c (make-config))
  (print-config c)
  (when (needs-install-root? (cfg-targets c))
    (build-install-root! c)
  ) ; end when needs install root
  (define finalizers
    (append-map
     (lambda (target)
       (match target
         ["release-plan" (build-release-plan! c) '()]
         ["release-ci" (build-release-ci! c) '()]
         ["brew" (build-brew! c)]
         ["brew-ci" (build-brew-ci! c)]
         ["source-release" (build-source-release! c)]
	 ["apt" (build-apt! c) '()]
	 ["apt-release" (build-apt-release! c)]
	 ["deb-spec" (build-deb-spec! c) '()]
	 ["deb-ci" (build-deb-ci! c) '()]
	 ["rpm-spec" (build-rpm-spec! c) '()]
	 ["rpm-ci" (build-rpm-ci! c) '()]
	 ["rpm" (build-rpm! c) '()]
         ["rpm-repo" (build-rpm-repo! c)]
         ["windows-portable-ci" (build-windows-ci! c) '()]
         [_ (error 'main f"unreachable target: {target}")]
       ) ; end match target
     ) ; end lambda target
     (cfg-targets c)
    ) ; end append-map finalizers
  ) ; end define finalizers
  (for ([finish! (in-list finalizers)])
    (finish!)
  ) ; end for finalizer
  (unless (or (cfg-keep-work? c) (cfg-dry-run? c))
    (delete-managed-dir-if-present! (build-path (cfg-work-dir c) "apt-root"))
    (delete-managed-dir-if-present! (build-path (cfg-work-dir c) "deb-parts"))
    (delete-managed-dir-if-present! (build-path (cfg-work-dir c) "brew"))
    (delete-managed-dir-if-present! (build-path (cfg-work-dir c) "brew-ci"))
    (delete-managed-dir-if-present! (build-path (cfg-work-dir c) "rpm"))
    (delete-managed-dir-if-present! (build-path (cfg-work-dir c) "rpm-source"))
    (delete-managed-dir-if-present! (build-path (cfg-stage-dir c) "brew-source"))
  ) ; end unless cleanup work dirs
  (println/flush "Done.")
) ; end define main

(module+ test
  (define test-root (find-system-path 'temp-dir))
  (define test-bottle-root-url "https://github.com/CutieDeng/homebrew-racket/releases/download/v9.2.2")
  (define test-sha256 (make-string 64 #\a))

  (define (test-cfg #:targets [targets '("brew")]
                    #:dry-run? [dry-run? #t]
                    #:update-formula? [update-formula? #t]
                    #:formula-build-mode [formula-build-mode "full"]
                    #:source-version [source-version "9.2.2"]
                    #:formula-version [formula-version "9.2.2"]
                    #:rpm-system [rpm-system "el9"]
                    #:rpm-release [rpm-release "1"]
                    #:rpm-arch [rpm-arch "x86_64"]
                    #:with-docs? [with-docs? #f]
                    #:brew-packages [brew-packages '()])
    (cfg targets
         (build-path test-root "racket-root")
         (build-path test-root "racket-root")
         (build-path test-root "package-config.rktd")
         source-version
         formula-version
         "racket9"
         "1"
         "/usr"
         (build-path test-root "artifacts")
         (build-path test-root "work")
         (build-path test-root "stage")
         (build-path test-root "install-root")
         "1"
         #f
         #f
         dry-run?
         "make"
         "tar"
         "dpkg-deb"
         "ar"
         "xz"
         "auto"
         "rpmbuild"
         "rpm"
         "createrepo_c"
         "amd64"
         rpm-system
         rpm-release
         rpm-arch
         "Cutie Deng <cutiedeng@users.noreply.github.com>"
         "Racket programming language"
         "MIT OR Apache-2.0"
         "https://racket-lang.org/"
         test-bottle-root-url
         (build-path test-root "homebrew-racket")
         (build-path test-root "homebrew-racket" "Formula" "racket@9.rb")
         update-formula?
         formula-build-mode
         (build-path test-root "brew-ci-config.rktd")
         (build-path test-root "source-release-config.rktd")
         #f
         #f
         #f
         #f
         (build-path test-root "apt-release-config.rktd")
         #f
         #f
	         #f
	         #f
	         (build-path test-root "deb-repo-config.rktd")
	         (build-path test-root "deb-ci-config.rktd")
	         (build-path test-root "rpm-repo-config.rktd")
	         (build-path test-root "rpm-ci-config.rktd")
	         (build-path test-root "windows-ci-config.rktd")
	         (build-path test-root "deb-racket")
	         "ubuntu2404"
	         "1"
	         (build-path test-root "rpm-racket")
	         (build-path test-root "package-racket")
         "cutiedeng-racket"
         "CutieDeng Racket RPM Repository"
         "https://raw.githubusercontent.com/CutieDeng/rpm-racket/main/repo/$basearch"
         #t
         #f
         'unset
         #f
         #f
         #f
         #f
         #f
         #f
         #f
         #f
         "ruby"
         with-docs?
         brew-packages
         '())
  ) ; end define test-cfg

  (define test-brew-ci-config
    #hash((formula . "racket@9")
          (artifact-prefix . "bottles")
          (bottle-rebuild . 1)
          (bottle-runners . (#hash((os . "macos-26"))
                             #hash((os . "ubuntu-latest")
                                   (container . "ghcr.io/homebrew/brew:main"))
                             #hash((os . "ubuntu-24.04-arm")
                                   (container . "ghcr.io/homebrew/brew:main"))))
          (syntax-runners . (#hash((os . "macos-15-intel"))))))

  (define (formula-version-before-sha? content)
    (begin
      (define version-start (regexp-first-start #px"(?m:^  version \"[^\"]+\")" content))
      (define sha-start (regexp-first-start #px"(?m:^  sha256 \"[0-9a-f]{64}\")" content))
      (and version-start sha-start (< version-start sha-start))
    ) ; end begin formula-version-before-sha?
  ) ; end define formula-version-before-sha?

  (test-case "brew target names and package closure stay stable"
    (define c (test-cfg #:brew-packages '("sandbox-lib" "custom-extra")))
    (define packages (brew-source-packages c))
    (check-equal? (catalog-lookup-version "9.2") "9.2")
    (check-equal? (catalog-lookup-version "9.2.2") "9.2")
    (define config-path (make-temporary-file "package-racket-config~a.rktd"))
    (dynamic-wind
      void
      (lambda ()
        (write-brew-config! config-path "9.2.2")
        (define cfg (call-with-input-file config-path read))
        (check-equal? (hash-ref cfg 'installation-name) "9.2.2")
        (check-equal? (hash-ref cfg 'pkg-catalog-lookup-version) "9.2")
        (check-equal? (hash-ref cfg 'catalogs)
                      (list "../../share/racket/self-catalog"
                            "https://download.racket-lang.org/releases/9.2/catalog/"
                            #f)))
      (lambda ()
        (when (file-exists? config-path)
          (delete-file config-path))))
    (check-equal? (normalize-targets '("all" "brew-ci" "source-release" "apt-release"))
                  '("brew-ci" "brew" "source-release" "apt" "apt-release" "rpm"))
    (check-equal? (normalize-targets '("rpm-repo" "rpm" "rpm-spec"))
                  '("rpm-spec" "rpm" "rpm-repo"))
    (check-equal? (normalize-targets '("rpm-repo" "rpm"))
                  '("rpm" "rpm-repo"))
    (check-equal? (normalize-targets '("windows-portable-ci"))
                  '("windows-portable-ci"))
    (check-equal? (normalize-rpm-arch "arm64") "aarch64")
    (check-equal? (normalize-rpm-arch "amd64") "x86_64")
    (check-equal? (brew-source-tgz-name c) "racket-minimal-9.2.2-src.tgz")
    (check-equal? (rpm-package-name c) "racket9-9.2.2-1.2.cached.el9.x86_64.rpm")
    (check-equal? (rpm-package-name c "postinstall")
                  "racket9-9.2.2-1.1.postinstall.el9.x86_64.rpm")
    (check-equal? (brew-pkg-info-value "sandbox-lib"
                                       "0123456789012345678901234567890123456789")
                  "#s(pkg-info (catalog \"sandbox-lib\") \"0123456789012345678901234567890123456789\" #t)")
    (check-equal? (brew-pkg-info-value "tstring"
                                       "0123456789012345678901234567890123456789")
                  "#s((sc-pkg-info pkg-info 3) (catalog \"tstring\") \"0123456789012345678901234567890123456789\" #f \"tstring\")")
    (check-true (and (member "sandbox-lib" packages string=?) #t))
    (check-true (and (member "errortrace-lib" packages string=?) #t))
    (check-true (and (member "source-syntax" packages string=?) #t))
    (check-true (and (member "at-exp-lib" packages string=?) #t))
    (check-equal? (brew-package-link-name "at-exp-lib") 'root)
    (check-true (and (member "share/pkgs/at-exp-lib/at-exp/lang/reader.rkt"
                             (brew-required-package-files c)
                             string=?)
                     #t))
    (check-true (and (member "root (#\"pkgs\" #\"at-exp-lib\")"
                             (brew-required-link-needles c)
                             string=?)
                     #t))
    (check-true (and (member "\"at-exp-lib\""
                             (brew-required-pkgs-db-needles c)
                             string=?)
                     #t))
    (check-true (and (member "custom-extra" packages string=?) #t))
    (check-equal? (count (lambda (name) (string=? name "sandbox-lib")) packages) 1)
    (check-false (member "racket-aarch64-macosx-4" packages string=?))
    (check-false (member "racket-index" packages string=?))
    (define docs-packages (brew-source-packages (test-cfg #:with-docs? #t)))
    (for ([name (in-list '("racket-index"
                           "scribble-lib"
                           "scribble-html-lib"
                           "net-lib"
                           "srfi-lite-lib"
                           "compatibility-lib"
                           "planet-lib"
                           "draw-lib"))])
      (check-true (and (member name docs-packages string=?) #t) name)
      (check-equal? (brew-package-link-name name) 'root)
    ) ; end for docs package
    (check-false (member "draw-aarch64-linux-natipkg-3" docs-packages string=?))
  ) ; end test-case brew package closure

  (test-case "brew docs patch removes draw platform package dependencies exactly"
    (define pkgs-dir (make-temporary-file "package-racket-draw-pkgs~a" 'directory))
    (dynamic-wind
      void
      (lambda ()
        (make-directory* (build-path pkgs-dir "draw-lib"))
        (write-text-file!
         (build-path pkgs-dir "draw-lib" "info.rkt")
         (string-append "(define deps '(\"base\" "
                        (string-join brew-draw-lib-excluded-dependencies " ")
                        "))\n"))
        (patch-brew-draw-lib-info! pkgs-dir)
        (define patched-content
          (file->string (build-path pkgs-dir "draw-lib" "info.rkt")))
        (for ([dependency (in-list brew-draw-lib-excluded-dependencies)])
          (check-false (string-contains? patched-content dependency))
        ) ; end for removed draw dependency
      ) ; end lambda patch draw info
      (lambda ()
        (delete-directory/files pkgs-dir)
      ) ; end lambda cleanup draw info
    ) ; end dynamic-wind draw info
  ) ; end test-case brew docs patch

  (test-case "brew source pruning removes Chez documentation assets"
    (define src-dir (make-temporary-file "package-racket-src~a" 'directory))
    (dynamic-wind
      void
      (lambda ()
        (for ([rel (in-list brew-source-pruned-source-dirs)])
          (define dir (apply build-path src-dir rel))
          (make-directory* dir)
          (write-text-file! (build-path dir "asset") "unused")
        ) ; end for create pruned dirs
        (define kept-dir (build-path src-dir "ChezScheme" "c"))
        (make-directory* kept-dir)
        (write-text-file! (build-path kept-dir "scheme.c") "kept")
        (prune-brew-source-assets! src-dir)
        (for ([rel (in-list brew-source-pruned-source-dirs)])
          (check-false (directory-exists? (apply build-path src-dir rel)))
        ) ; end for pruned dirs gone
        (check-true (file-exists? (build-path kept-dir "scheme.c")))
      ) ; end lambda prune source assets
      (lambda ()
        (delete-directory/files src-dir)
      ) ; end lambda cleanup source assets
    ) ; end dynamic-wind source assets
  ) ; end test-case brew source pruning

  (test-case "rpm system release and arch stay explicit"
    (define el9 (test-cfg #:rpm-system "el9"
                          #:rpm-release "1"
                          #:rpm-arch "x86_64"))
    (define fc40 (test-cfg #:rpm-system "fc40"
                           #:rpm-release "2"
                           #:rpm-arch "x86_64"))
    (define fc41 (test-cfg #:rpm-system "fc41"
                           #:rpm-release "2"
                           #:rpm-arch "x86_64"))
    (define fc43 (test-cfg #:rpm-system "fc43"
                           #:rpm-release "2"
                           #:rpm-arch "x86_64"))
    (define fc44 (test-cfg #:rpm-system "fc44"
                           #:rpm-release "2"
                           #:rpm-arch "x86_64"))
    (define openeuler2203 (test-cfg #:rpm-system "openeuler2203"
                                    #:rpm-release "1"
                                    #:rpm-arch "aarch64"))
    (define openeuler2403 (test-cfg #:rpm-system "openeuler2403"
                                    #:rpm-release "1"
                                    #:rpm-arch "aarch64"))
    (check-equal? (rpm-release el9) "1.2.cached.el9")
    (check-equal? (rpm-release el9 "postinstall") "1.1.postinstall.el9")
    (check-equal? (rpm-package-name el9) "racket9-9.2.2-1.2.cached.el9.x86_64.rpm")
    (check-equal? (rpm-release fc40) "2.2.cached.fc40")
    (check-equal? (rpm-package-name fc40) "racket9-9.2.2-2.2.cached.fc40.x86_64.rpm")
    (check-equal? (rpm-release fc41) "2.2.cached.fc41")
    (check-equal? (rpm-package-name fc41) "racket9-9.2.2-2.2.cached.fc41.x86_64.rpm")
    (check-equal? (rpm-release fc43) "2.2.cached.fc43")
    (check-equal? (rpm-package-name fc43) "racket9-9.2.2-2.2.cached.fc43.x86_64.rpm")
    (check-equal? (rpm-release fc44) "2.2.cached.fc44")
    (check-equal? (rpm-package-name fc44) "racket9-9.2.2-2.2.cached.fc44.x86_64.rpm")
    (check-equal? (rpm-release openeuler2203) "1.2.cached.openeuler2203")
    (check-equal? (rpm-package-name openeuler2203) "racket9-9.2.2-1.2.cached.openeuler2203.aarch64.rpm")
    (check-equal? (rpm-release openeuler2403) "1.2.cached.openeuler2403")
    (check-equal? (rpm-package-name openeuler2403) "racket9-9.2.2-1.2.cached.openeuler2403.aarch64.rpm")
    (check-exn exn:fail?
               (lambda ()
                 (assert-rpm-system "openeuler")
               ) ; end lambda generic openeuler
    ) ; end check-exn generic openeuler
  ) ; end test-case rpm explicit system release arch

  (test-case "deb md5sums track payload files only"
    (define deb-root (make-temporary-file "package-racket-deb-root~a" 'directory))
    (dynamic-wind
      void
      (lambda ()
        (make-directory* (build-path deb-root "usr" "bin"))
        (make-directory* (build-path deb-root "DEBIAN"))
        (write-text-file! (build-path deb-root "usr" "bin" "racket") "abc")
        (write-text-file! (build-path deb-root "DEBIAN" "control") "Package: racket9\n")
        (define lines (deb-md5sum-lines deb-root))
        (check-true (and (member "900150983cd24fb0d6963f7d28e17f72  usr/bin/racket"
                                 lines
                                 string=?)
                         #t))
        (check-false
         (ormap (lambda (line) (string-contains? line "DEBIAN/control")) lines))
        (write-deb-md5sums! deb-root)
        (define md5-content (file->string (build-path deb-root "DEBIAN" "md5sums")))
        (check-true (string-contains? md5-content "usr/bin/racket"))
        (check-false (string-contains? md5-content "DEBIAN/control"))
      ) ; end lambda write md5sums
      (lambda ()
        (delete-directory/files deb-root)
      ) ; end lambda cleanup md5sums
    ) ; end dynamic-wind deb md5sums
  ) ; end test-case deb md5sums

  (test-case "formula-version drives brew and apt while rpm and deb-racket keep version plus release"
    (define c (test-cfg #:source-version "9.2.2"
                        #:formula-version "9.2.2.1"))
    (check-equal? (brew-source-tgz-name c) "racket-minimal-9.2.2-src.tgz")
    (check-equal? (apt-deb-name c) "racket9_9.2.2.1-1_amd64.deb")
    (check-equal? (deb-generated-package-name c "1" "ubuntu2404" "amd64")
                  "racket9_9.2.2-1.ubuntu2404.2.cached_amd64.deb")
    (check-equal? (rpm-package-name c) "racket9-9.2.2-1.2.cached.el9.x86_64.rpm")
    (check-equal? (brew-tgz-member-path c "src/README.txt")
                  "racket-9.2.2/src/README.txt")
    (define content (formula-content/full c test-sha256))
    (check-true
     (string-contains? content
                       "url \"https://github.com/CutieDeng/racket/releases/download/v9.2.2/racket-minimal-9.2.2-src.tgz\""))
    (check-true (string-contains? content "version \"9.2.2.1\""))
    (check-true (formula-version-before-sha? content))
    (check-true (string-contains? content "assert_match \"9.2.2\""))
    (check-false (string-contains? content "Welcome to Racket v9.2.2.1 [cs]."))
    (define publish-content (publish-workflow-content c test-brew-ci-config))
    (check-true (string-contains? publish-content "RELEASE_TAG: v9.2.2"))
    (check-true (string-contains? publish-content "gh release create \"$RELEASE_TAG\""))
    (define rpm-root (make-temporary-file "package-racket-rpm-spec~a" 'directory))
    (dynamic-wind
      void
      (lambda ()
        (make-directory* (build-path (cfg-install-root c) "usr" "bin"))
        (make-directory* (build-path (cfg-install-root c) "usr" "lib" "racket" "collects"))
        (write-text-file! (build-path (cfg-install-root c) "usr" "bin" "racket")
                          "#!/bin/sh\n")
        (write-text-file! (build-path (cfg-install-root c) "usr" "lib" "racket" "collects" "main.rkt")
                          "#lang racket/base\n")
        (define spec-path (build-path rpm-root "racket9.spec"))
        (write-rpm-spec! c
                         spec-path
                         "https://github.com/CutieDeng/racket/releases/download/v9.2.2/racket-minimal-9.2.2-src.tgz"
                         test-sha256)
        (define file-list (rpm-file-list c))
        (define spec-content (file->string spec-path))
        (check-true (string-contains? spec-content "Version: 9.2.2"))
        (check-false (string-contains? spec-content "Version: 9.2.2.1"))
        (check-true (string-contains? spec-content "%global package_system el9"))
        (check-true (string-contains? spec-content "%global package_release 1"))
        (check-true (string-contains? spec-content "Release: %{package_release}.2.cached.%{package_system}"))
        (check-true (string-contains? spec-content "Source0: https://github.com/CutieDeng/racket/releases/download/v9.2.2/racket-minimal-9.2.2-src.tgz"))
        (check-true (string-contains? spec-content "Requires: libedit"))
        (check-false (string-contains? spec-content "Source1:"))
        (check-true (string-contains? spec-content "%global __brp_compress %{nil}"))
        (check-true (string-contains? spec-content "%global debug_package %{nil}"))
        (check-true (string-contains? spec-content ".rackboot ELF section"))
        (check-true (string-contains? spec-content "%global source_sha256"))
        (check-true (string-contains? spec-content "Source0 sha256 mismatch"))
        (check-true (string-contains? spec-content "%files -f %{name}.files"))
        (check-true
         (string-contains? spec-content
                           "printf '%s %s\\n' '%%dir' \"$rel\" >> \"$manifest\""))
        (check-false (string-contains? spec-content "printf '%%dir %s\\n'"))
        (check-true (string-contains? spec-content "/etc"))
        (check-true
         (string-contains? spec-content
                           "grep -Eq '^(%dir )?(/bin|/boot|/dev|/etc"))
        (check-false (string-contains? spec-content "/usr/bin/racket"))
        (check-true (and (member "/usr/bin/racket" file-list string=?) #t))
        (check-true (and (member "%dir /usr/lib/racket" file-list string=?) #t))
        (check-true (and (member "/usr/lib/racket/collects/main.rkt" file-list string=?) #t))
        (check-false (member "/usr" file-list string=?))
        (check-false (member "%dir /usr" file-list string=?))
      ) ; end lambda write rpm spec
      (lambda ()
        (delete-directory/files rpm-root)
        (delete-directory/files (cfg-install-root c))
      ) ; end lambda cleanup rpm spec
    ) ; end dynamic-wind rpm spec
  ) ; end test-case formula-version package-manager outputs

  (test-case "incremental Formula source update normalizes Homebrew component order"
    (define c (test-cfg #:formula-build-mode "incremental"))
    (define formula-dir (make-temporary-file "package-racket-formula-order~a" 'directory))
    (dynamic-wind
      void
      (lambda ()
        (define formula-path (build-path formula-dir "racket@9.rb"))
        (write-text-file!
         formula-path
         f"{(generated-code-notice "#")}class RacketAT9 < Formula
  desc \"Modern programming language in the Lisp/Scheme family\"
  homepage \"https://racket-lang.org/\"
  url \"https://github.com/CutieDeng/racket/releases/download/v9.2.2/racket-minimal-9.2.2-src.tgz\"
  sha256 \"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\"
  version \"9.2.2\"
  license any_of: [\"MIT\", \"Apache-2.0\"]

  on_intel do
    depends_on \"openssl@3\"
  end

  on_linux do
    depends_on \"ncurses\"
  end

  def racket_config
    etc/\"racket/config.rktd\"
  end

  def install
    args = %W[
      --sysconfdir={(ruby-interpolate "etc")}
    ]
    config_entries = [
      \"(default-scope . \\\"installation\\\")\",
      \"(compiled-file-cache-roots . (user system))\",
      \"(compiled-file-system-cache-root . \\\"{(ruby-interpolate "var")}/cache/racket/compiled\\\")\",
    ].join(\" \")
    inreplace \"etc/config.rktd\", /\\)\\)\\n$/, \") \" + config_entries + \")\\n\"
    system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"
    remove_precompiled_cache
  end

  def post_install
    system bin/\"raco\", \"setup\", \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\"
  end

  def remove_precompiled_cache
    rm_r Dir[\"#{{prefix}}/**/compiled\"].sort_by(&:length).reverse
  end

  test do
    assert_match \"9.2.2\", shell_output(\"racket -e '(displayln (version))'\")
  end
end
")
        (set-formula-source! c formula-path test-sha256)
        (define content (file->string formula-path))
        (check-true (formula-version-before-sha? content))
        (check-true (string-contains? content f"sha256 \"{test-sha256}\""))
        (check-true (string-contains? content "(compiled-file-system-cache-root . \\\"#{system_cache_root}\\\")"))
        (check-true (string-contains? content "content.sub!(/\\)\\s*\\z/"))
	        (check-true (string-contains? content "system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"\n    configure_racket\n    # Bottles and source builds alike"))
	        (check-false (string-contains? content "source_racket_config"))
	        (check-false (string-contains? content "configure_racket source_racket_config"))
	        (check-true (string-contains? content "racket_config.atomic_write content"))
	        (check-true (string-contains? content "--sysconfdir=#{libexec}\n"))
	        (check-true (string-contains? content "libexec/\"racket/config.rktd\""))
	        (check-false (string-contains? content "--sysconfdir=#{etc}"))
	        (check-false (string-contains? content "etc/\"racket/config.rktd\""))
	        (check-false (string-contains? content "inreplace racket_config"))
	        (check-false (string-contains? content "inreplace \"etc/config.rktd\""))
	        (check-false (string-contains? content "racket_config.write"))
	        (check-false (string-contains? content "if build.bottle?"))
	        (check-false (string-contains? content "def post_install"))
	        (check-true (string-contains? content "configure_racket\n    # Bottles and source builds alike"))
	        (check-true (string-contains? content "preserve_compiled_cache_dir?"))
	        (check-true (string-contains? content "system_cache_populated?"))
		        (check-true (string-contains? content "prefix/\"var/cache/racket/compiled#{share}/racket/collects\""))
		        (check-true (string-contains? content "with_setup_bootstrap_config"))
		        (check-true (string-contains? content "could not prepare Racket setup bootstrap config"))
				        (check-true (string-contains? content "system bin/\"racket\", \"-U\", \"-G\", config_dir.to_s, \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",\n             \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\", \"--no-launcher\""))
        (check-false (string-contains? content "var/cache/racket/compiled#{prefix}/share"))
        (check-false (string-contains? content "#{var}/cache/racket/compiled"))
      ) ; end lambda update formula
      (lambda ()
        (delete-directory/files formula-dir)
      ) ; end lambda cleanup formula
    ) ; end dynamic-wind formula order
  ) ; end test-case incremental Formula order

  (test-case "generated code notice uses public source URL"
    (define notice (generated-code-notice "#"))
    (check-true (string-contains? notice f"Source of truth: {generated-source-url}"))
    (check-false (string-contains? notice (clean-path-string script-dir)))
  ) ; end test-case generated code notice source URL

  (test-case "full brew Formula template keeps runtime checks and dependencies"
    (define content (formula-content/full (test-cfg) test-sha256))
    ;; the config names this keg's directories, so it must live in the keg:
    ;; Homebrew keeps an existing HOMEBREW_PREFIX/etc file across upgrades
    (check-true (string-contains? content "--sysconfdir=#{libexec}\n"))
    (check-true (string-contains? content "libexec/\"racket/config.rktd\""))
    (check-true (string-contains? content "assert_equal (libexec/\"racket\").to_s, File.expand_path(config_dir)"))
    (check-true (string-contains? content "raco pkg install --scope installation"))
    (check-false (string-contains? content "--sysconfdir=#{etc}"))
    (check-false (string-contains? content "etc/\"racket/config.rktd\""))
    (for ([needle (in-list (list "class RacketAT9 < Formula"
                                 generated-code-notice-marker
                                 "url \"https://github.com/CutieDeng/racket/releases/download/v9.2.2/racket-minimal-9.2.2-src.tgz\""
                                 f"sha256 \"{test-sha256}\""
                                 "version \"9.2.2\""
                                 "on_intel do\n    depends_on \"openssl@3\"\n  end"
                                 "formula_opt_lib(\"openssl@3\")"
                                 "if Hardware::CPU.intel?"
                                 "if OS.mac? && Hardware::CPU.intel?"
                                 "(require openssl) (displayln ssl-available?)"
                                 "(require racket/random/generator) (displayln rktrandom-available?)"
                                 "refute_match(/libssl|libcrypto/, output)"
                                 "depends_on \"ncurses\""
                                 "depends_on \"zlib-ng-compat\""
                                 "require \"pty\""
                                 "require racket/pvector"
                                 "interactive-packages-ok"
	                                 "compiled-file-cache-roots"
	                                 "(compiled-file-system-cache-root . \\\"#{system_cache_root}\\\")"
		                                 "system bin/\"raco\", \"setup\", \"--no-user\", \"--no-zo\"\n\n    config_entries = ["
		                                 "racket_config.atomic_write content\n\n    # Bottles and source builds alike"
			                                 "with_setup_bootstrap_config"
			                                 "could not prepare Racket setup bootstrap config"
					                                 "system bin/\"racket\", \"-U\", \"-G\", config_dir.to_s, \"-N\", \"raco\", \"-l-\", \"raco\", \"setup\",\n             \"--system\", \"--no-user\", \"--reset-cache\", \"-D\", \"--no-pkg-deps\", \"--no-launcher\""
		                                 "system_cache_root.mkpath"
                                 "preserved_root = system_cache_root.cleanpath"
                                 "Dir[\"#{prefix}/**/compiled\"].sort_by(&:length).reverse_each"
                                 "prefix/\"var/cache/racket/compiled#{share}/racket/collects\""
	                                 "refute_empty Dir[\"#{root}/**/compiled/*.zo\"]"
                                 "interactive_packages.write <<~RACKET"
                                 "shell_output(\"#{bin}/racket #{interactive_packages}\")"
                                 "brew-empty-home-ok"
                                 "printf 'f\\\"hi\\\""
                                 "refute_match(/no readline support/"
                                 "LD_DEBUG=libs"
                                 "DYLD_PRINT_LIBRARIES=1"))])
      (check-true (string-contains? content needle) needle)
    ) ; end for formula needle
    ;; Homebrew/SingleUseMethod (brew 7.0.21) rejects single-caller helpers
    (for ([method (in-list '("configure_racket" "system_cache_roots" "system_cache_populated?"
                             "setup_system_cache" "preserve_compiled_cache_dir?"
                             "remove_precompiled_cache"))])
      (check-false (string-contains? content (string-append "def " method)) method)
    ) ; end for inlined methods
    (check-true (formula-version-before-sha? content))
    (check-false (string-contains? content "inreplace racket_config, prefix, opt_prefix"))
	    (check-true (string-contains? content "content.sub!(/\\)\\s*\\z/"))
	    (check-false (string-contains? content "inreplace racket_config"))
    (check-false (string-contains? content "inreplace \"etc/config.rktd\""))
    (check-false (string-contains? content "Fixing up Cellar references"))
    (check-false (string-contains? content "Formula[\"openssl@3\"].opt_lib"))
    (check-false (string-contains? content "libssl.rkt"))
    (check-false (string-contains? content "libcrypto.rkt"))
    (check-false (string-contains? content "shared_library(\"libssl\")"))
    (check-false (string-contains? content "#{var}/cache/racket/compiled"))
    (check-false (string-contains? content "assert_match(/\\e\\["))
  ) ; end test-case full Formula template

  ;; Preflight for tap CI: `brew test-bot --only-tap-syntax` runs `brew
  ;; style`, whose cops change with Homebrew (7.0.21 added SingleUseMethod
  ;; and SimpleInterpolation and failed the release-9.3.34 bottles). Runs
  ;; only where brew is installed; set PACKAGE_RACKET_SKIP_BREW_STYLE to skip.
  (test-case "rpm-ci runs listed systems in dependency images"
    (define (target id system arch runner container packages)
      (hash 'id id 'rpm-system system 'rpm-release "1" 'rpm-arch arch 'runner runner
            'container container 'jobs 2 'setup-packages packages))
    (define base-config
      (hash 'release-tag "release-9.3.34-r1"
            'release-name "Racket 9.3.34 RPM packages R1"
            'artifact-prefix "rpm"
            'create-release #t
            'targets (list (target "fc44-x86_64" "fc44" "x86_64" "ubuntu-24.04" "fedora:44"
                                   '("gcc" "make" "rpm-build"))
                           (target "openeuler2403-aarch64" "openeuler2403" "aarch64"
                                   "ubuntu-24.04-arm" "openeuler/openeuler:24.03-lts"
                                   '("gcc" "make" "rpm-build")))))
    (define image-config
      (hash-set* base-config
                 'dependency-image "ghcr.io/cutiedeng/rpm-racket-deps"
                 'dependency-image-systems '("openeuler2403")
                 'dependency-image-epoch "2026-12"))
    ;; off unless configured: no image job, no registry login
    (define plain (rpm-ci-workflow-content (test-cfg) base-config))
    (check-false (string-contains? plain "dependency-images:"))
    (check-false (string-contains? plain "credentials:"))
    (check-false (string-contains? plain "packages: read"))
    (define with (rpm-ci-workflow-content (test-cfg) image-config))
    (define ref
      (rpm-ci-image-ref (rpm-ci-dependency-image-config image-config)
                        (list-ref (hash-ref image-config 'targets) 1)))
    (check-regexp-match #px"^ghcr\\.io/cutiedeng/rpm-racket-deps:openeuler2403-aarch64-[0-9a-f]{16}$" ref)
    (check-true (string-contains? with "  dependency-images:\n"))
    (check-true (string-contains? with "    needs: dependency-images\n"))
    (check-true (string-contains? with "      packages: write\n"))
    ;; image rows run in -ghcr jobs with credentials; the other rows'
    ;; jobs have no credentials key (GitHub rejects empty values) and do
    ;; not wait for the image job
    (check-true (string-contains? with "  build-rpm-ghcr:\n"))
    (check-true (string-contains? with "  test-rpm-transactions-ghcr:\n    name: transactions ${{ matrix.rpm_system }} ${{ matrix.rpm_arch }}\n    needs: build-rpm-ghcr\n"))
    (check-true (string-contains? with "    needs:\n      - build-rpm\n      - test-rpm-transactions\n      - build-rpm-ghcr\n      - test-rpm-transactions-ghcr\n"))
    (check-equal? (length (regexp-match* #rx"      credentials:\n        username: \\${{ github.actor }}\n" with)) 2)
    (check-equal? (length (regexp-match* #rx"    needs: dependency-images\n" with)) 1)
    (check-false (string-contains? with "matrix.ghcr"))
    (define (job-text content id)
      (cadr (regexp-match (pregexp (string-append "\n  " (regexp-quote id) ":\n(.*?)\n  [a-z-]+:\n")) content)))
    (check-false (string-contains? (job-text with "build-rpm") "credentials:"))
    (check-false (string-contains? (job-text with "build-rpm") "needs:"))
    (check-true (string-contains? (job-text with "build-rpm") "container: 'fedora:44'"))
    (check-false (string-contains? (job-text with "build-rpm") ref))
    (check-false (string-contains? (job-text with "test-rpm-transactions") "credentials:"))
    (check-true (string-contains? (job-text with "test-rpm-transactions-ghcr") "credentials:"))
    ;; the validator accepts what the generator writes, also when every
    ;; row is on an image and there are no plain jobs
    (define all-image-config
      (hash-set image-config 'targets (list (list-ref (hash-ref image-config 'targets) 1))))
    (define all-image (rpm-ci-workflow-content (test-cfg) all-image-config))
    (check-false (string-contains? all-image "  build-rpm:\n"))
    (check-true (string-contains? all-image "  build-rpm-ghcr:\n"))
    ;; the validator rejects an install site that bypasses the helper
    (let ([path (make-temporary-file "rpm-ci-workflow-~a.yml")]
          [bypassed (string-replace with "install_local_rpms \"${rpm_files[0]}\"" "$pm -y install \"${rpm_files[0]}\"" #:all? #f)])
      (dynamic-wind
       void
       (lambda ()
         (call-with-output-file path #:exists 'truncate (lambda (o) (write-string bypassed o)))
         (check-exn #rx"without install_local_rpms"
                    (lambda () (validate-rpm-ci-workflow! (test-cfg) image-config path))))
       (lambda () (delete-file path))))
    (check-true (string-contains? with "rpm -q --whatprovides $(cat /etc/rpm-racket-deps-image) >/dev/null; then"))
    (check-true (string-contains? with "failed after changing the installed packages"))
    (for ([config (in-list (list image-config all-image-config))]
          [content (in-list (list with all-image))])
      (define path (make-temporary-file "rpm-ci-workflow-~a.yml"))
      (dynamic-wind
       void
       (lambda ()
         (call-with-output-file path #:exists 'truncate (lambda (o) (write-string content o)))
         (check-not-exn (lambda () (validate-rpm-ci-workflow! (test-cfg) config path))))
       (lambda () (delete-file path))))
    (check-true (string-contains? (job-text with "build-rpm-ghcr") f"container: '{ref}'"))
    ;; the build and transaction rows of the listed system use the image,
    ;; the image row records its base; fedora keeps its base container
    ;; one build row (both cache modes) and one transaction row
    (check-equal? (length (regexp-match* (regexp-quote f"container: '{ref}'") with)) 2)
    (check-true (string-contains? with f"- image: '{ref}'\n            base: 'openeuler/openeuler:24.03-lts'"))
    ;; the image carries the transaction packages and the runtime Requires too
    (check-true (string-contains? with "packages: 'createrepo_c findutils gcc libedit make rpm-build'"))
    ;; the recipe writes the marker the install helper looks for; in the
    ;; image the built RPM installs with every repository disabled, and
    ;; both install sites go through the helper in every job
    (check-true (string-contains? with "$pm clean all; echo $PACKAGES > /etc/rpm-racket-deps-image'"))
    (check-true (string-contains? with "              before=$(rpm -qa | sort)\n              if $pm -y --disablerepo='*' install \"$@\"; then\n"))
    (check-true (string-contains? with "::warning::offline install of"))
    (for ([id (in-list '("build-rpm" "build-rpm-ghcr"))])
      (check-equal? (length (regexp-match* #rx"install_local_rpms \"\\${rpm_files\\[0\\]}\"" (job-text with id))) 2))
    (check-false (regexp-match? #rx"\\$pm -y install \"(\\${rpm_files|\\$postinstall_rpm)" with))
    (check-equal? (length (regexp-match* #rx"install_local_rpms \"\\$postinstall_rpm\"" with)) 2)
    ;; the spec's Requires come from the same list
    (check-true (string-contains? (rpm-spec-content (test-cfg)) "\nRequires: libedit\n"))
    ;; the tag follows the package set and the epoch
    (define (ref-of config)
      (rpm-ci-image-ref (rpm-ci-dependency-image-config config)
                        (list-ref (hash-ref config 'targets) 1)))
    (check-not-equal? ref (ref-of (hash-set image-config 'dependency-image-epoch "2027-01")))
    (check-not-equal?
     ref
     (ref-of (hash-set image-config 'targets
                       (list (car (hash-ref image-config 'targets))
                             (hash-set (list-ref (hash-ref image-config 'targets) 1)
                                       'setup-packages '("gcc" "make" "perl" "rpm-build"))))))
    (check-exn #rx"must not include el9"
               (lambda ()
                 (rpm-ci-dependency-image-config
                  (hash-set image-config 'dependency-image-systems '("el9")))))
    (check-exn #rx"lowercase ghcr.io image name without a tag"
               (lambda ()
                 (rpm-ci-dependency-image-config
                  (hash-set image-config 'dependency-image "ghcr.io/CutieDeng/deps:latest"))))
    ;; the jobs log in to ghcr with GITHUB_TOKEN, so other registries are refused
    (check-exn #rx"lowercase ghcr.io image name without a tag"
               (lambda ()
                 (rpm-ci-dependency-image-config
                  (hash-set image-config 'dependency-image "quay.io/cutiedeng/deps"))))
    ;; one failed image does not skip the rows that use no image
    (check-true (string-contains? with "    needs: dependency-images\n    if: ${{ !cancelled() }}\n"))
    (check-true (string-contains? with "grep -qiE 'no such manifest|manifest unknown'")))

  (test-case "publishing jobs must each be gated to refs/heads/main"
    (define (workflow publish-if deploy-if)
      (string-append
       "jobs:\n  build:\n    runs-on: x\n"
       "  publish:\n" publish-if "    needs: build\n"
       "  deploy:\n" deploy-if "    needs: publish\n"))
    (define gate "    if: github.ref == 'refs/heads/main'\n")
    (check-not-exn
     (lambda () (assert-jobs-gated-to-main! 'test (workflow gate gate) '("publish" "deploy"))))
    ;; the gate on the other job does not cover this one
    (check-exn #rx"job publish is not gated"
               (lambda () (assert-jobs-gated-to-main! 'test (workflow "" gate) '("publish" "deploy"))))
    (check-exn #rx"job deploy is not gated"
               (lambda () (assert-jobs-gated-to-main! 'test (workflow gate "") '("publish" "deploy"))))
    (check-exn #rx"has no job missing"
               (lambda () (assert-jobs-gated-to-main! 'test (workflow gate gate) '("missing")))))

  (test-case "full Formula template passes brew style"
    (define brew (find-executable-path "brew"))
    (when (and brew (not (getenv "PACKAGE_RACKET_SKIP_BREW_STYLE")))
      (define dir (make-temporary-directory "package-racket-brew-style-~a"))
      (dynamic-wind
       void
       (lambda ()
         (define formula (build-path dir "Formula" "racket@9.rb"))
         (make-directory* (build-path dir "Formula"))
         (call-with-output-file formula
           (lambda (o) (write-string (formula-content/full (test-cfg) test-sha256) o)))
         (define out (open-output-string))
         (define ok?
           (parameterize ([current-output-port out]
                          [current-error-port out]
                          [current-directory dir])
             (system* brew "style" "Formula/racket@9.rb")))
         (check-true ok? (get-output-string out))
         (check-true (string-contains? (get-output-string out) "no offenses detected")
                     (get-output-string out)))
       (lambda ()
         (delete-directory/files dir)))
    ) ; end when brew available
  ) ; end test-case brew style

  (test-case "within-docs Formula template checks raco docs command"
    (define content (formula-content/full (test-cfg #:with-docs? #t) test-sha256))
    (check-true (string-contains? content "raco docs --help"))
    (check-true (string-contains? content "raco doc --help"))
    (check-true (string-contains? content "assert_match \"search-terms\", output"))
    (define formula-path (make-temporary-file "package-racket-formula~a.rb"))
    (dynamic-wind
      void
      (lambda ()
        (write-text-file! formula-path content)
        (validate-formula-file! (test-cfg #:with-docs? #t) formula-path)
      ) ; end lambda validate formula
      (lambda ()
        (delete-file formula-path)
      ) ; end lambda cleanup formula
    ) ; end dynamic-wind formula
  ) ; end test-case within-docs Formula template

  (test-case "real rpm CI config avoids el9 minimal package conflicts"
    (define config (read-rktd-hash 'rpm-ci-config (build-path script-dir "rpm-ci-config.rktd")))
    (validate-rpm-ci-config! config)
    (define targets (rpm-ci-normalized-targets config))
    (define el9
      (for/first ([target (in-list targets)]
                  #:when (string=? (hash-ref target 'id) "el9-x86_64"))
        target
      ) ; end for/first el9 target
    ) ; end define el9
    (check-true (and el9 #t))
    (define el9-packages (hash-ref el9 'setup-packages))
    (check-false (member "coreutils" el9-packages string=?))
    (check-false (member "curl" el9-packages string=?))
    (check-true (and (member "findutils" el9-packages string=?) #t))
    (check-true (and (member "rpm-build" el9-packages string=?) #t))
  ) ; end test-case real rpm CI config el9

  (test-case "brew CI config and workflows keep bottle publication contract"
    (validate-brew-ci-config! test-brew-ci-config)
    (define c (test-cfg #:targets '("brew-ci")))
    (define tests-content (tests-workflow-content c test-brew-ci-config))
    (define publish-content (publish-workflow-content c test-brew-ci-config))
    (for ([needle (in-list (list "macos-26"
                                 generated-code-notice-marker
                                 "ubuntu-latest"
                                 "ubuntu-24.04-arm"
                                 "ghcr.io/homebrew/brew:main"
                                 "brew test-bot --only-tap-syntax --tap="
                                 "*.bottle*.tar.gz"
                                 "if-no-files-found: error"))])
      (check-true (string-contains? tests-content needle) needle)
    ) ; end for tests workflow needle
    (for ([needle (in-list (list "shell: bash"
                                 generated-code-notice-marker
                                 "set -euo pipefail"
                                 "BOTTLE_REBUILD: 1"
                                 "brew test-bot --only-tap-syntax --tap="
                                 "normalize_bottle_json"
                                 "normalized_bottle_jsons"
                                 "URI.decode_www_form_component"
                                 "Digest::SHA256.file"
                                 "brew bottle --merge --write --no-commit"
                                 "gh release upload"
                                 "((CI \"brew publish bottles\" update-bottle-metadata)"
                                 "\"[skip bottles]\""
                                 "\"[skip ci]\""
                                 "ubuntu-24.04-arm"))])
      (check-true (string-contains? publish-content needle) needle)
    ) ; end for publish workflow needle
  ) ; end test-case brew CI publication contract

  (test-case "brew CI config rejects missing bottle runners"
    (check-exn exn:fail:user?
               (lambda ()
                 (validate-brew-ci-config!
                  #hash((formula . "racket@9")
                        (artifact-prefix . "bottles")
                        (bottle-rebuild . 1)
                        (bottle-runners . ())
                        (syntax-runners . ()))))
    ) ; end check-exn missing bottle runners
  ) ; end test-case brew CI config validation
) ; end module+ test

(module+ main
  (main))

;; release-plan checks that need `test-cfg`, which is defined above
(module+ test
  ;; the archive's release tag follows the kind
  (let ([config-path (make-temporary-file "release-config-~a.rktd")])
    (call-with-output-file config-path #:exists 'truncate/replace
      (lambda (out) (write (hash 'bottle-root-base "https://example.invalid/download") out)))
    (define (plan-for tag)
      (make-release-plan (struct-copy cfg (test-cfg) [release-tag tag] [release-config config-path])))
    (check-equal? (release-plan-source-release-tag (plan-for "release-9.3.12-rc2")) "release-9.3.12-rc2")
    (check-equal? (release-plan-source-release-tag (plan-for "release-9.3.12")) "release-9.3.12")
    (check-equal? (release-plan-source-release-tag (plan-for "pkg-9.3.12.3")) "release-9.3.12")
    (check-equal? (release-plan-bottle-root-url (plan-for "release-9.3.12-rc2")) "https://example.invalid/download/release-9.3.12-rc2")
    (delete-file config-path))
) ; end module+ test release-plan with test-cfg
