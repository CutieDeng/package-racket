#lang reader tstring/lang/reader racket/base

(require rackunit
         racket/file
         racket/list
         racket/path
         racket/port
         racket/runtime-path
         racket/string
         racket/system)

(define-runtime-path package-root "..")
(define package-script (build-path package-root "package-racket.rkt"))
(define racket-bin
  (or (find-executable-path "racket")
      (raise-user-error 'package-racket-test "racket executable not found")))

(define (path-arg path)
  (path->string (simplify-path (path->complete-path path))))

(define (read-config path)
  (call-with-input-file path read))

(define (write-text! path content)
  (begin
    (make-directory* (or (path-only path) (current-directory)))
    (call-with-output-file path
      #:exists 'truncate/replace
      (lambda (out)
        (display content out)
      ) ; end lambda out
    ) ; end call-with-output-file
  ) ; end begin write-text!
) ; end define write-text!

(define (with-temp-dir proc)
  (begin
    (define dir (make-temporary-file "package-racket-test~a" 'directory))
    (dynamic-wind
      void
      (lambda ()
        (proc dir)
      ) ; end lambda run temp test
      (lambda ()
        (delete-directory/files dir)
      ) ; end lambda cleanup temp dir
    ) ; end dynamic-wind
  ) ; end begin with-temp-dir
) ; end define with-temp-dir

(define (make-fake-racket-root! base)
  (begin
    (define root (build-path base "racket-root"))
    (make-directory* (build-path root "racket" "src" "version"))
    (make-directory* (build-path root "racket" "collects"))
    (write-text!
     (build-path root "racket" "src" "version" "racket_version.h")
     "#define MZSCHEME_VERSION_X 9
#define MZSCHEME_VERSION_Y 3
#define MZSCHEME_VERSION_Z 5
#define MZSCHEME_VERSION_W 0
")
    ;; pb boot files, which the brew target requires in the checkout
    (define pb-dir (build-path root "racket" "src" "ChezScheme" "boot" "pb"))
    (make-directory* pb-dir)
    (for ([name (in-list '("petite.boot" "scheme.boot" "equates.h" "scheme.h"))])
      (write-text! (build-path pb-dir name) f"fake {name}\n")
    ) ; end for fake pb files
    root
  ) ; end begin make-fake-racket-root!
) ; end define make-fake-racket-root!

(define (make-fake-homebrew-tap! base)
  (begin
    (define tap (build-path base "homebrew-racket"))
    (make-directory* (build-path tap ".git"))
    (make-directory* (build-path tap ".github" "workflows"))
    (write-text!
     (build-path tap "Formula" "racket@9.rb")
     "class RacketAT9 < Formula
  url \"https://github.com/CutieDeng/racket/releases/download/v9.3.5/racket-minimal-9.3.5-src.tgz\"
  sha256 \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"
  test do
    assert_match \"9.3.5\", shell_output(\"racket -v\")
  end
end
")
    tap
  ) ; end begin make-fake-homebrew-tap!
) ; end define make-fake-homebrew-tap!

(define (make-fake-rpm-repo! base)
  (begin
    (define repo (build-path base "rpm-racket"))
    (make-directory* (build-path repo ".git"))
    repo
  ) ; end begin make-fake-rpm-repo!
) ; end define make-fake-rpm-repo!

(define (make-fake-deb-repo! base)
  (begin
    (define repo (build-path base "deb-racket"))
    (make-directory* (build-path repo ".git"))
    repo
  ) ; end begin make-fake-deb-repo!
) ; end define make-fake-deb-repo!

(define (make-fake-windows-repo! base)
  (begin
    (define repo (build-path base "win-racket"))
    (make-directory* (build-path repo ".git"))
    repo
  ) ; end begin make-fake-windows-repo!
) ; end define make-fake-windows-repo!

(define (write-brew-ci-config! path)
  (write-text!
   path
   "#hash((formula . \"racket@9\")
      (artifact-prefix . \"bottles\")
      (bottle-rebuild . 1)
      (bottle-runners . (#hash((os . \"macos-26\"))
                         #hash((os . \"ubuntu-latest\")
                               (container . \"ghcr.io/homebrew/brew:main\"))
                         #hash((os . \"ubuntu-24.04-arm\")
                               (container . \"ghcr.io/homebrew/brew:main\"))))
      (syntax-runners . (#hash((os . \"macos-15-intel\")))))
"))

(define (write-source-release-config! path asset-name)
  (write-text!
   path
   f"#hash((source-release-repo . \"CutieDeng/racket\")
      (source-release-tag . \"v9.3.5\")
      (source-release-asset . \"{asset-name}\")
      (source-release-token-file . \"missing-token.rktd\")
      (replace-release-asset . #t))
"))

  (define (write-apt-release-config! path asset-name)
    (write-text!
     path
   f"#hash((apt-release-repo . \"CutieDeng/racket\")
      (apt-release-tag . \"v9.3.5\")
      (apt-release-asset . \"{asset-name}\")
      (apt-release-token-file . \"missing-token.rktd\")
      (replace-release-asset . #t))
"))

  (define (write-derived-apt-release-config! path)
    (write-text!
     path
     "#hash((apt-release-repo . \"CutieDeng/racket\")
      (apt-release-token-file . \"missing-token.rktd\")
      (replace-release-asset . #t))
"))

  (define (write-rpm-repo-config! path root)
    (write-text!
     path
     f"#hash((rpm-repo-root . \"{(path-arg root)}\")
      (rpm-repo-id . \"cutiedeng-racket\")
      (rpm-repo-name . \"CutieDeng Racket RPM Repository\")
      (rpm-repo-baseurl . \"https://raw.githubusercontent.com/CutieDeng/rpm-racket/main/repo/$basearch\")
      (rpm-repo-enabled . #t)
      (rpm-repo-gpgcheck . #f))
"))

  (define (write-deb-repo-config! path root)
    (write-text!
     path
     f"#hash((deb-repo-root . \"{(path-arg root)}\")
      (deb-system . \"ubuntu2404\")
      (deb-release . \"1\")
      (deb-arch . \"amd64\"))
"))

  (define (write-deb-ci-config! path)
    (write-text!
     path
     "#hash((release-tag . \"v9.3.5\")
      (release-name . \"Racket 9.3.5 DEB packages\")
      (artifact-prefix . \"deb\")
      (create-release . #t)
      (targets . (#hash((id . \"debian12-amd64\")
                        (deb-system . \"debian12\")
                        (deb-release . \"1\")
                        (deb-arch . \"amd64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"debian:12\")
                        (jobs . 2)
                        (setup-packages . (\"build-essential\" \"curl\" \"dpkg-dev\" \"libedit-dev\" \"libffi-dev\" \"libssl-dev\" \"zlib1g-dev\")))
                  #hash((id . \"ubuntu2204-amd64\")
                        (deb-system . \"ubuntu2204\")
                        (deb-release . \"1\")
                        (deb-arch . \"amd64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"ubuntu:22.04\")
                        (jobs . 2)
                        (setup-packages . (\"build-essential\" \"curl\" \"dpkg-dev\" \"libedit-dev\" \"libffi-dev\" \"libssl-dev\" \"zlib1g-dev\")))
                  #hash((id . \"ubuntu2404-arm64\")
                        (deb-system . \"ubuntu2404\")
                        (deb-release . \"1\")
                        (deb-arch . \"arm64\")
                        (runner . \"ubuntu-24.04-arm\")
                        (container . \"ubuntu:24.04\")
                        (jobs . 2)
                        (setup-packages . (\"build-essential\" \"curl\" \"dpkg-dev\" \"libedit-dev\" \"libffi-dev\" \"libssl-dev\" \"zlib1g-dev\"))))))
"))

  (define (write-rpm-ci-config! path)
    (write-text!
     path
     "#hash((release-tag . \"v9.3.5\")
      (release-name . \"Racket 9.3.5 RPM packages\")
      (artifact-prefix . \"rpm\")
      (create-release . #t)
      (targets . (#hash((id . \"el9-x86_64\")
                        (rpm-system . \"el9\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"x86_64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"quay.io/centos/centos:stream9\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\")))
                  #hash((id . \"fc40-x86_64\")
                        (rpm-system . \"fc40\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"x86_64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"fedora:40\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\")))
                  #hash((id . \"fc43-x86_64\")
                        (rpm-system . \"fc43\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"x86_64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"fedora:43\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\")))
                  #hash((id . \"fc44-x86_64\")
                        (rpm-system . \"fc44\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"x86_64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"fedora:44\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\")))
                  #hash((id . \"openeuler2203-aarch64\")
                        (rpm-system . \"openeuler2203\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"arm64\")
                        (runner . \"ubuntu-24.04-arm\")
                        (container . \"openeuler/openeuler:22.03-lts\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\")))
                  #hash((id . \"openeuler2203-x86_64\")
                        (rpm-system . \"openeuler2203\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"x86_64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"openeuler/openeuler:22.03-lts\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\")))
                  #hash((id . \"openeuler2403-aarch64\")
                        (rpm-system . \"openeuler2403\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"arm64\")
                        (runner . \"ubuntu-24.04-arm\")
                        (container . \"openeuler/openeuler:24.03-lts\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\")))
                  #hash((id . \"openeuler2403-x86_64\")
                        (rpm-system . \"openeuler2403\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"x86_64\")
                        (runner . \"ubuntu-24.04\")
                        (container . \"openeuler/openeuler:24.03-lts\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\"))))))
"))

  (define (write-invalid-rpm-ci-config! path)
    (write-text!
     path
     "#hash((release-tag . \"v9.3.5\")
      (release-name . \"Racket 9.3.5 RPM packages\")
      (artifact-prefix . \"rpm\")
      (create-release . #t)
      (targets . (#hash((id . \"bad-openeuler\")
                        (rpm-system . \"openeuler\")
                        (rpm-release . \"1\")
                        (rpm-arch . \"arm64\")
                        (runner . \"ubuntu-24.04-arm\")
                        (container . \"openeuler/openeuler:24.03-lts\")
                        (jobs . 2)
                        (setup-packages . (\"bash\" \"curl\" \"rpm\" \"rpm-build\" \"tar\"))))))
"))

  (define (write-windows-ci-config! path root #:publish-release? [publish-release? #t])
    (write-text!
     path
     f"#hash((windows-repo-root . \"{(path-arg root)}\")
      (runner . \"windows-2022\")
      (arch . \"x86_64\")
      (msvc-arch . \"x64\")
      (windows-targets . (#hash((arch . \"x86_64\")
                                (runner . \"windows-2022\")
                                (msvc-arch . \"x64\")
                                (inno-arch . \"x64compatible\"))))
      (nmake-target . \"plain-install\")
      (build-jobs . 2)
      (portable-dir-name . \"racket9\")
      (artifact-prefix . \"windows\")
      (publish-release . {(if publish-release? "#t" "#f")})
      (release-repo . \"CutieDeng/racket\")
      (release-tag . \"v9.3.5\")
      (release-name . \"Racket 9.3.5 Windows portable\")
      (create-release . #f)
      (token-secret . \"WINDOWS_RELEASE_TOKEN\"))
"))

(define (run-command! who program args #:cwd [cwd #f])
  (begin
    (define out (open-output-string))
    (define err (open-output-string))
    (define exit-code
      (parameterize ([current-output-port out]
                     [current-error-port err]
                     [current-input-port (open-input-string "")]
                     [current-directory (or cwd (current-directory))])
        (apply system*/exit-code program args)
      ) ; end parameterize command
    ) ; end define exit-code
    (unless (zero? exit-code)
      (raise-user-error who
                        f"command failed with exit {exit-code}: {(string-join args " ")}
stdout:
{(get-output-string out)}
stderr:
{(get-output-string err)}")
    ) ; end unless command success
  ) ; end begin run-command!
) ; end define run-command!

(define (make-fake-deb! deb-path)
  (begin
    (define ar-bin
      (or (find-executable-path "ar")
          (raise-user-error 'make-fake-deb! "ar executable not found")))
    (define parts (make-temporary-file "package-racket-deb-parts~a" 'directory))
    (dynamic-wind
      void
      (lambda ()
        (write-text! (build-path parts "debian-binary") "2.0\n")
        (write-text! (build-path parts "control.tar.xz") "control")
        (write-text! (build-path parts "data.tar.xz") "data")
        (make-directory* (or (path-only deb-path) (current-directory)))
        (run-command!
         'make-fake-deb!
         ar-bin
         (list "-qSc"
               (path-arg deb-path)
               "debian-binary"
               "control.tar.xz"
               "data.tar.xz")
         #:cwd parts)
      ) ; end lambda make deb
      (lambda ()
        (delete-directory/files parts)
      ) ; end lambda cleanup deb parts
    ) ; end dynamic-wind
  ) ; end begin make-fake-deb!
) ; end define make-fake-deb!

;; The repository's own package-config.rktd and source-release-config.rktd
;; are rewritten by the release workflow on every release, so tests never
;; read them: unless a test passes its own, run-package supplies fixtures
;; pinned to the 9.3.5 era that the fake racket root and the expected
;; strings below describe.
(define fixture-source-version "9.3.5")
(define fixture-formula-version "9.3.5.2")
(define fixture-source-release-tag "v9.3.5")

(define (write-fixture-configs! dir)
  (begin
    (write-text!
     (build-path dir "package-config.rktd")
     f"#hash((source-version . \"{fixture-source-version}\")
      (formula-version . \"{fixture-formula-version}\"))
")
    (write-text!
     (build-path dir "source-release-config.rktd")
     f"#hash((source-release-repo . \"CutieDeng/racket\")
      (source-release-tag . \"{fixture-source-release-tag}\")
      (source-release-token-file . \"missing-token.rktd\")
      (replace-release-asset . #t))
")
  ) ; end begin write-fixture-configs!
) ; end define write-fixture-configs!

(define (with-fixture-config-args args proc)
  (with-temp-dir
   (lambda (dir)
     (write-fixture-configs! dir)
     (define (supplied? option) (member option args))
     (proc (append (if (supplied? "--package-config")
                       '()
                       (list "--package-config" (path-arg (build-path dir "package-config.rktd"))))
                   (if (supplied? "--source-release-config")
                       '()
                       (list "--source-release-config" (path-arg (build-path dir "source-release-config.rktd"))))
                   args)))))

(define (run-package args)
  (with-fixture-config-args
   args
   (lambda (full-args)
     (define out (open-output-string))
     (define err (open-output-string))
     (define exit-code
       (parameterize ([current-output-port out]
                      [current-error-port err]
                      [current-input-port (open-input-string "")]
                      [current-directory package-root])
         (apply system*/exit-code
                racket-bin
                (cons (path-arg package-script) full-args))
       ) ; end parameterize package run
     ) ; end define exit-code
     (values exit-code (get-output-string out) (get-output-string err)))
  ) ; end with-fixture-config-args
) ; end define run-package

(define (run-package/success args)
  (begin
    (define-values (exit-code out err) (run-package args))
    (check-equal? exit-code
                  0
                  f"package-racket failed
stdout:
{out}
stderr:
{err}")
    (values out err)
  ) ; end begin run-package/success
) ; end define run-package/success

(define (combined-output out err)
  f"{out}
{err}")

(define (check-contains text needle)
  (check-true (and (string-contains? text needle) #t)
              f"missing output text: {needle}
actual output:
{text}"))

(define (check-not-contains text needle)
  (check-false (and (string-contains? text needle) #t)
               f"unexpected output text: {needle}
actual output:
{text}"))

(define (literal-position text needle)
  (define positions
    (regexp-match-positions (regexp (regexp-quote needle)) text))
  (and positions (caar positions)))

(module+ test
  (test-case "release-plan dry-run prints the plan and writes nothing"
    (with-temp-dir
      (lambda (dir)
        (define-values (out err)
          (run-package/success (list "--target" "release-plan" "--release-tag" "release-9.4.7" "--dry-run"
                                     "--artifact-dir" (path-arg (build-path dir "art")))))
        (define text (combined-output out err))
        (check-contains text "Release tag: release-9.4.7 (source)")
        (check-contains text "Release formula version: 9.4.7.1")
        (check-contains text "Release RPM tag: release-9.4.7-r1")
        (check-contains text "Would rewrite")
        (check-not-contains text "Rewrote"))))

  (test-case "release-plan rewrites temporary config copies and reads them back"
   (with-temp-dir
    (lambda (dir)
    (define names '("package-config" "source-release-config" "apt-release-config" "deb-repo-config"
                    "deb-ci-config" "rpm-ci-config" "windows-ci-config" "brew-ci-config" "release-config"))
    (for ([name (in-list names)])
      (copy-file (build-path package-root (string-append name ".rktd"))
                 (build-path dir (string-append name ".rktd"))))
    (define (opt name) (list (string-append "--" name) (path-arg (build-path dir (string-append name ".rktd")))))
    (define common
      (append (opt "package-config") (opt "source-release-config") (opt "apt-release-config")
              (opt "deb-repo-config") (opt "deb-ci-config") (opt "rpm-ci-config")
              (opt "windows-ci-config") (opt "brew-ci-config") (opt "release-config")
              (list "--artifact-dir" (path-arg (build-path dir "art")))))
    (define plan-out (build-path dir "plan.rktd"))
    (define-values (out err)
      (run-package/success (append (list "--target" "release-plan" "--release-tag" "pkg-9.4.7.3"
                                         "--release-plan-out" (path-arg plan-out))
                                   common)))
    (check-contains (combined-output out err) "Rewrote")
    (define plan (read-config plan-out))
    (check-equal? (hash-ref plan 'kind) 'pkg)
    (check-equal? (hash-ref plan 'formula-version) "9.4.7.3")
    (check-equal? (hash-ref plan 'source-asset) "racket-minimal-9.4.7-src.tgz")
    (check-equal? (hash-ref (read-config (build-path dir "package-config.rktd")) 'source-version) "9.4.7")
    (check-equal? (hash-ref (read-config (build-path dir "deb-repo-config.rktd")) 'deb-release) "3")
    (for ([target (in-list (hash-ref (read-config (build-path dir "deb-ci-config.rktd")) 'targets))])
      (check-equal? (hash-ref target 'deb-release) "3"))
    (check-equal? (hash-ref (read-config (build-path dir "rpm-ci-config.rktd")) 'release-tag) "release-9.4.7-r3")
    (check-equal? (hash-ref (read-config (build-path dir "windows-ci-config.rktd")) 'release-name)
                  "Racket 9.4.7 Windows portable")
    (check-equal? (hash-ref (read-config (build-path dir "brew-ci-config.rktd")) 'bottle-rebuild) 3)
    ;; a second run with the same tag changes nothing
    (define-values (out2 err2)
      (run-package/success (append (list "--target" "release-plan" "--release-tag" "pkg-9.4.7.3") common)))
    (check-not-contains (combined-output out2 err2) "Rewrote"))))

  (test-case "release-plan rejects an upstream-style v tag"
    (with-temp-dir
      (lambda (dir)
        (define-values (exit-code out err)
          (run-package (list "--target" "release-plan" "--release-tag" "v9.4.7"
                             "--artifact-dir" (path-arg (build-path dir "art")))))
        (check-not-equal? exit-code 0)
        (check-contains (combined-output out err) "unrecognized release tag"))))

  (test-case "release-ci dry-run names both workflows and writes nothing"
    (with-temp-dir
      (lambda (dir)
        (define root (make-fake-racket-root! dir))
        (define ci-root (build-path dir "package-racket"))
        (make-directory* ci-root)
        (define-values (out err)
          (run-package/success (list "--target" "release-ci" "--dry-run"
                                     "--notify-root" (path-arg root)
                                     "--release-ci-root" (path-arg ci-root)
                                     "--artifact-dir" (path-arg (build-path dir "art")))))
        (define text (combined-output out err))
        (check-contains text "Would generate release workflow:")
        (check-contains text "Would generate notify workflow:")
        (check-false (file-exists? (build-path ci-root ".github" "workflows" "release.yml")))
        (check-false (file-exists? (build-path root ".github" "workflows" "notify-packaging.yml"))))))

  (test-case "release-ci generates validated release and notify workflows"
    (with-temp-dir
      (lambda (dir)
        (define root (make-fake-racket-root! dir))
        (define ci-root (build-path dir "package-racket"))
        (make-directory* ci-root)
        (define args (list "--target" "release-ci"
                           "--notify-root" (path-arg root)
                           "--release-ci-root" (path-arg ci-root)
                           "--artifact-dir" (path-arg (build-path dir "art"))))
        (define-values (out err) (run-package/success args))
        (define release-path (build-path ci-root ".github" "workflows" "release.yml"))
        (define notify-path (build-path root ".github" "workflows" "notify-packaging.yml"))
        (check-true (file-exists? release-path))
        (check-true (file-exists? notify-path))
        (define release-text (file->string release-path))
        (define notify-text (file->string notify-path))
        (define release-config (read-config (build-path package-root "release-config.rktd")))
        (check-contains release-text "GENERATED RELEASE WORKFLOW")
        (check-contains release-text (hash-ref release-config 'dispatch-event))
        (check-contains release-text (hash-ref release-config 'bootstrap-formula))
        (check-contains release-text (string-append "secrets." (hash-ref release-config 'push-token-secret)))
        (check-contains release-text "--target release-plan")
        (check-contains release-text "--create-release")
        ;; rc regenerates the downstream repositories and pushes them to `rc`
        (check-not-contains release-text "if: needs.plan.outputs.kind != 'rc'")
        (check-contains release-text "if [ \"$KIND\" = rc ]; then branch=rc; push_flags=(--force); fi")
        (check-contains release-text "push \"${push_flags[@]}\" origin \"HEAD:$branch\"")
        (check-contains release-text "if: steps.plan.outputs.kind != 'rc'")
        (check-contains notify-text (hash-ref release-config 'package-repo))
        (check-contains notify-text (string-append "secrets." (hash-ref release-config 'dispatch-token-secret)))
        ;; regenerating over generated files is allowed and idempotent
        (define-values (out2 err2) (run-package/success args))
        (check-equal? (file->string release-path) release-text)
        ;; a hand-written file in the way is refused
        (write-text! release-path "name: something else\n")
        (define-values (exit-code out3 err3) (run-package args))
        (check-not-equal? exit-code 0)
        (check-contains (combined-output out3 err3) "without generated marker"))))

  (test-case "release-ci leaves win-racket out when windows-release is #f"
    (with-temp-dir
      (lambda (dir)
        (define root (make-fake-racket-root! dir))
        (define base-config (read-config (build-path package-root "release-config.rktd")))
        (define (generate windows-release)
          (define ci-root (build-path dir (format "ci-~a" windows-release)))
          (make-directory* ci-root)
          (define config-path (build-path dir (format "release-config-~a.rktd" windows-release)))
          (write-text! config-path
                       (format "~s\n" (hash-set base-config 'windows-release windows-release)))
          (run-package/success (list "--target" "release-ci"
                                     "--release-config" (path-arg config-path)
                                     "--notify-root" (path-arg root)
                                     "--release-ci-root" (path-arg ci-root)
                                     "--artifact-dir" (path-arg (build-path dir "art"))))
          (file->string (build-path ci-root ".github" "workflows" "release.yml")))
        (define without (generate #f))
        (check-false (string-contains? without "win-racket"))
        (check-false (string-contains? without "windows-portable-ci"))
        (check-contains without "for dir in cutiedeng/homebrew-racket deb-racket rpm-racket; do")
        (check-contains without "--target rpm-ci \\")
        (define with (generate #t))
        (check-contains with "- name: Checkout win-racket")
        (check-contains with "--target rpm-ci --target windows-portable-ci \\")
        (check-contains with "--windows-repo-root ../win-racket \\")
        (check-contains with "for dir in cutiedeng/homebrew-racket deb-racket rpm-racket win-racket; do")
        ;; a non-boolean value is refused
        (define bad-path (build-path dir "release-config-bad.rktd"))
        (write-text! bad-path (format "~s\n" (hash-set base-config 'windows-release "no")))
        (define-values (exit-code out err)
          (run-package (list "--target" "release-ci"
                             "--release-config" (path-arg bad-path)
                             "--notify-root" (path-arg root)
                             "--release-ci-root" (path-arg (build-path dir "ci-#f"))
                             "--artifact-dir" (path-arg (build-path dir "art")))))
        (check-not-equal? exit-code 0)
        (check-contains (combined-output out err) "windows-release must be #t or #f"))))

  (test-case "production packaging revisions stay synchronized"
    ;; the release number is the last component of formula-version; every
    ;; other config must agree with it (release-plan keeps them so)
    (define package-config (read-config (build-path package-root "package-config.rktd")))
    (define source-version (hash-ref package-config 'source-version))
    (define formula-version (hash-ref package-config 'formula-version))
    (check-regexp-match (regexp (string-append "^" (regexp-quote source-version) "\\.[1-9][0-9]*$")) formula-version)
    (define expected-release (last (string-split formula-version ".")))

    (define deb-repo-config (read-config (build-path package-root "deb-repo-config.rktd")))
    (check-equal? (hash-ref deb-repo-config 'deb-release) expected-release)

    (define deb-ci-config (read-config (build-path package-root "deb-ci-config.rktd")))
    (for ([target (in-list (hash-ref deb-ci-config 'targets))])
      (check-equal? (hash-ref target 'deb-release) expected-release))

    (define rpm-ci-config (read-config (build-path package-root "rpm-ci-config.rktd")))
    (for ([target (in-list (hash-ref rpm-ci-config 'targets))])
      (check-equal? (hash-ref target 'rpm-release) expected-release))
    (define source-release-config (read-config (build-path package-root "source-release-config.rktd")))
    (check-equal? (hash-ref rpm-ci-config 'release-tag)
                  (string-append (hash-ref source-release-config 'source-release-tag) "-r" expected-release))

    (define brew-ci-config (read-config (build-path package-root "brew-ci-config.rktd")))
    (check-equal? (hash-ref brew-ci-config 'bottle-rebuild) (string->number expected-release))
  )

  (test-case "homebrew formula preserves system cache while pruning ordinary compiled dirs"
    (check-contains (file->string package-script)
                    "preserved_root = system_cache_root.cleanpath")
    (check-contains (file->string package-script)
                    "Dir[\\\"{rb-prefix}/**/compiled\\\"].sort_by(&:length).reverse_each")
    (check-contains (file->string package-script)
                    "next if dir.end_with?(\\\"/info-domain/compiled\\\")")
  ) ; end test-case homebrew compiled cleanup preserves cache

  (test-case "apt dry-run is isolated from apt-release config and writes no artifacts"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (define-values (out err)
         (run-package/success
          (list "--target" "apt"
                "--racket-root" (path-arg racket-root)
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--apt-release-config" (path-arg (build-path tmp "missing-apt-release.rktd"))
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: apt")
       (check-contains text "APT package:")
       (check-contains text "racket9_9.3.5.2-1_amd64.deb")
       (check-not-contains text "APT release config:")
       (check-false (directory-exists? artifact-dir))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case apt dry-run isolation

  (test-case "rpm arm64 dry-run normalizes to aarch64 and writes no artifacts"
    (with-temp-dir
     (lambda (tmp)
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (define-values (out err)
         (run-package/success
          (list "--target" "rpm"
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--rpm-system" "openeuler2403"
                "--rpm-release" "1"
                "--rpm-arch" "arm64"
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: rpm")
       (check-contains text "Formula/package version: 9.3.5.2")
       (check-contains text "RPM target arch: aarch64")
       (check-contains text "RPM target system: openeuler2403")
       (check-contains text "RPM package version: 9.3.5")
       (check-contains text "RPM package release base: 1")
       (check-contains text "RPM package release (cached/default): 1.2.cached.openeuler2403")
       (check-contains text "RPM package release (postinstall/optional): 1.1.postinstall.openeuler2403")
       (check-contains text "RPM package prefix: /usr")
       (check-contains text "RPM source archive: https://github.com/CutieDeng/racket/releases/download/v9.3.5/racket-minimal-9.3.5-src.tgz")
       (check-contains text "racket9-9.3.5-1.2.cached.openeuler2403.aarch64.rpm")
       (check-contains text "racket9-9.3.5-1.1.postinstall.openeuler2403.aarch64.rpm")
       (check-contains text "SPECS/racket9-cached.spec")
       (check-contains text "SPECS/racket9-postinstall.spec")
       (check-contains text "--target aarch64")
       (check-contains text "package_system openeuler2403")
       (check-contains text "package_release 1")
       (check-not-contains text "make -C")
       (check-not-contains text "payload.tar.gz")
       (check-false (directory-exists? artifact-dir))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm arm64 dry-run

  (test-case "rpm dry-run rejects missing explicit system"
    (with-temp-dir
     (lambda (tmp)
       (define-values (exit-code out err)
         (run-package
          (list "--target" "rpm"
                "--artifact-dir" (path-arg (build-path tmp "artifacts"))
                "--work-dir" (path-arg (build-path tmp "work"))
                "--rpm-release" "1"
                "--rpm-arch" "arm64"
                "--dry-run")))
       (check-not-equal? exit-code 0)
       (check-contains (combined-output out err) "--rpm-system is required")
       (check-false (directory-exists? (build-path tmp "artifacts")))
       (check-false (directory-exists? (build-path tmp "work")))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm missing system

  (test-case "rpm dry-run rejects generic openeuler system"
    (with-temp-dir
     (lambda (tmp)
       (define-values (exit-code out err)
         (run-package
          (list "--target" "rpm"
                "--artifact-dir" (path-arg (build-path tmp "artifacts"))
                "--work-dir" (path-arg (build-path tmp "work"))
                "--rpm-system" "openeuler"
                "--rpm-release" "1"
                "--rpm-arch" "arm64"
                "--dry-run")))
       (check-not-equal? exit-code 0)
       (check-contains (combined-output out err)
                       "--rpm-system must be one of el9, fc40, fc41, fc43, fc44, openeuler2203, openeuler2403")
       (check-false (directory-exists? (build-path tmp "artifacts")))
       (check-false (directory-exists? (build-path tmp "work")))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm generic openeuler

  (test-case "rpm-spec dry-run generates no files and does not require racket root"
    (with-temp-dir
     (lambda (tmp)
       (define rpm-repo-root (make-fake-rpm-repo! tmp))
       (define config-path (build-path tmp "rpm-repo-config.rktd"))
       (write-rpm-repo-config! config-path rpm-repo-root)
       (define-values (out err)
         (run-package/success
          (list "--target" "rpm-spec"
                "--rpm-system" "openeuler2403"
                "--rpm-release" "1"
                "--rpm-arch" "arm64"
                "--rpm-repo-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: rpm-spec")
       (check-contains text "RPM target arch: aarch64")
       (check-contains text "RPM target system: openeuler2403")
       (check-contains text "RPM package release (cached/default): 1.2.cached.openeuler2403")
       (check-contains text "RPM repo config:")
       (check-contains text "Would generate RPM SPEC scaffold in:")
       (check-contains text "Would generate RPM SPEC file:")
       (check-not-contains text "Racket root:")
       (check-false (directory-exists? (build-path rpm-repo-root "SPECS")))
       (check-false (directory-exists? (build-path rpm-repo-root "scripts")))
       (check-false (file-exists? (build-path rpm-repo-root "racket9.repo")))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm-spec dry-run

  (test-case "rpm-spec writes spec sources and scripts only"
    (with-temp-dir
     (lambda (tmp)
       (define rpm-repo-root (make-fake-rpm-repo! tmp))
       (write-text!
        (build-path rpm-repo-root "racket9.repo")
        "# GENERATED RPM REPOSITORY METADATA - DO NOT EDIT IN rpm-racket.\n")
       (make-directory* (build-path rpm-repo-root "repo"))
       (define artifact-dir (build-path tmp "artifacts"))
       (write-text! (build-path artifact-dir "racket-minimal-9.3.5-src.tgz") "fake source artifact")
       (define config-path (build-path tmp "rpm-repo-config.rktd"))
       (write-rpm-repo-config! config-path rpm-repo-root)
       (define-values (out err)
         (run-package/success
          (list "--target" "rpm-spec"
                "--rpm-system" "openeuler2403"
                "--rpm-release" "1"
                "--rpm-arch" "arm64"
                "--artifact-dir" (path-arg artifact-dir)
                "--rpm-repo-config" (path-arg config-path))))
       (define text (combined-output out err))
       (check-contains text "Generated RPM SPEC scaffold:")
       (define spec-path (build-path rpm-repo-root "SPECS" "racket9-cached.spec"))
       (define postinstall-spec-path
         (build-path rpm-repo-root "SPECS" "racket9-postinstall.spec"))
       (define common-path (build-path rpm-repo-root "scripts" "rpm-common.sh"))
       (define build-path* (build-path rpm-repo-root "scripts" "build-rpm.sh"))
       (define srpm-path (build-path rpm-repo-root "scripts" "build-srpm.sh"))
       (define verify-path (build-path rpm-repo-root "scripts" "verify-rpm.sh"))
       (define readme-file (build-path rpm-repo-root "README.md"))
       (for ([path (in-list (list spec-path
                                   postinstall-spec-path
                                   common-path
                                   build-path*
                                   srpm-path
                                   verify-path
                                   readme-file
                                   (build-path rpm-repo-root ".gitignore")
                                   (build-path rpm-repo-root "SOURCES" ".gitkeep")))])
         (check-true (file-exists? path) f"expected generated file: {(path-arg path)}")
       ) ; end for generated file
       (for ([path (in-list (list common-path build-path* srpm-path verify-path))])
         (check-true (not (zero? (bitwise-and (file-or-directory-permissions path 'bits) #o111)))
                     f"expected executable script: {(path-arg path)}")
       ) ; end for executable script
       (define spec-content (file->string spec-path))
       (define postinstall-spec-content (file->string postinstall-spec-path))
       (check-contains spec-content "%global cache_mode cached")
       (check-contains spec-content "%global package_system openeuler2403")
       (check-contains spec-content "%global package_release 1")
       (check-contains spec-content "Name: racket9")
       (check-contains spec-content "Release: %{package_release}.2.cached.%{package_system}")
       (check-contains spec-content "Provides: racket9(cache-mode-cached)")
       (check-contains spec-content "Obsoletes: racket9-cached < %{version}-%{package_release}")
       (check-contains postinstall-spec-content "%global cache_mode postinstall")
       (check-contains postinstall-spec-content "Name: racket9")
       (check-contains postinstall-spec-content "Release: %{package_release}.1.postinstall.%{package_system}")
       (check-contains postinstall-spec-content "Provides: racket9(cache-mode-postinstall)")
       (check-contains postinstall-spec-content "Obsoletes: racket9-cached < %{version}-%{package_release}")
       (check-contains spec-content "Source0: https://github.com/CutieDeng/racket/releases/download/v9.3.5/racket-minimal-9.3.5-src.tgz")
       (check-contains spec-content "Requires: libedit")
       (check-contains spec-content "BuildRequires: gcc")
       (check-contains spec-content "%ifnarch aarch64\nBuildRequires: openssl-devel\n%endif")
       (check-not-contains spec-content "collects/openssl/libssl.rkt")
       (check-contains spec-content "%global source_sha256")
       (check-contains spec-content "Source0 sha256 mismatch")
       (check-contains spec-content "%setup -q -n racket-9.3.5")
       (check-contains spec-content "make install DESTDIR=%{buildroot}")
       (check-contains spec-content "missing staged collects")
       (check-contains spec-content "runtime_config_dir=\"%{_sysconfdir}/racket\"")
       (check-contains spec-content "add_runtime_link")
       (check-contains spec-content "runtime staging link path already exists")
       (check-contains spec-content "-U -R \"$runtime_cache_root\" -X \"$runtime_collects_dir\" -G \"$setup_config_dir\" -N raco -l- raco setup")
       (check-contains spec-content "--no-launcher")
       (check-contains spec-content "racket -U -R \"$compiled_cache_root\"")
       (check-contains spec-content "runtime_pkgs_dir")
       (check-contains spec-content "move_cache_tree")
       (check-contains spec-content "runtime-keyed staged system compiled cache")
       (check-contains spec-content "runtime-keyed staged package compiled cache")
       (check-contains spec-content "racket-compiled-cache.log")
       (check-contains spec-content "could not prepare isolated Racket setup config")
       (check-contains spec-content "mktemp returned an empty Racket setup config directory")
       (check-contains spec-content "isolated setup config did not select the immutable cache root")
       (check-contains spec-content "isolated setup config did not select the dynamic cache root")
       (check-contains spec-content "setup leaked compiled files into the staged runtime tree")
       (check-contains spec-content "rm -rf \"$staged_cache_root\"")
       (check-contains spec-content "\"$racket_bin\" -U -R \"$runtime_cache_root\" -X \"$runtime_collects_dir\" -G \"$setup_config_dir\"")
       (check-contains spec-content "%posttrans")
       (check-contains spec-content "cleanup_posttrans")
       (check-not-contains spec-content "setup_jobs")
       (check-contains spec-content "rm -rf \"$compiled_cache_root\"")
       (check-contains spec-content "%{package_prefix}/bin/racket -U -R \"$compiled_cache_root\" -X %{package_prefix}/share/racket/collects -G \"$setup_config_dir\"")
       (check-contains spec-content "%files -f %{name}.files")
       (check-contains spec-content "%postun")
       (check-contains spec-content "%global immutable_cache_root %{package_prefix}/lib/racket/%{version}/compiled-cache")
       (check-contains spec-content "%global dynamic_cache_root /var/cache/racket/%{version}/compiled")
       (check-contains spec-content "rm -rf \"%{dynamic_cache_root}\"")
       (check-contains spec-content "Conflicts: racket-minimal")
       (check-not-contains spec-content "Conflicts: racket9")
       (check-not-contains spec-content "Provides: racket9-cached")
       (check-not-contains spec-content "AutoReqProv: no")
       (check-not-contains spec-content "-R same")
       (check-not-contains spec-content "setup_bootstrap_root=")
       (check-not-contains spec-content "--system")
       (check-not-contains spec-content "--reset-cache")
       (check-not-contains spec-content "--unsafe-delete-all")
       (check-not-contains spec-content "config.rktd.package-racket-final")
       (check-not-contains spec-content "packaged immutable cache is empty")
       (check-not-contains spec-content "find \"%{immutable_cache_root}\"")
       (check-not-contains spec-content "rpm -q --quiet")
       (check-not-contains spec-content "Source1:")
       (check-contains (file->string common-path) "prepare_source_archive")
       (check-not-contains (file->string common-path) "repository root is not a Git repository")
       (check-contains (file->string build-path*) "--source-archive")
       (check-not-contains (file->string build-path*) "--racket-root")
       (check-contains (file->string common-path) "DEFAULT_CACHE_MODE=cached")
       (check-contains (file->string common-path) "materialize_spec")
       (check-contains (file->string build-path*) "rpmbuild -ba")
       (check-contains (file->string build-path*) "--define \"_sysconfdir /etc\"")
       (check-contains (file->string srpm-path) "rpmbuild -bs")
       (check-contains (file->string srpm-path) "--cache-mode")
       (check-contains (file->string srpm-path) "materialize_spec")
       (check-contains (file->string srpm-path) "--define \"_sysconfdir /etc\"")
       (check-contains (file->string verify-path) "rpm -qip")
       (check-contains (file->string verify-path) "cached RPM payload does not include runtime-keyed collects cache")
       (check-contains (file->string verify-path) "cached RPM payload does not include runtime-keyed package cache")
       (check-contains (file->string verify-path) "cache-mode-$CACHE_MODE")
       (check-contains (file->string verify-path) "RPM scriptlets do not reset the compiled cache before Racket starts")
       (check-contains (file->string verify-path) "RPM scriptlets retain in-process compiled-cache reset options")
       (check-not-contains (file->string verify-path) "$PREFIX/bin/raco setup")
       (check-contains (file->string verify-path) "obsolete cross-package lifecycle checks")
       (check-contains (file->string verify-path) "racket compiled cache debug log")
       (check-contains (file->string readme-file) "generated RPM packaging and two-channel repository")
       (check-contains (file->string readme-file) "dnf --refresh distro-sync")
       (check-contains (file->string readme-file) "scripts/build-rpm.sh")
       (for ([system (in-list '("el9" "fc40" "fc41" "fc43" "fc44" "openeuler2203" "openeuler2403"))])
         (check-true (file-exists? (build-path rpm-repo-root f"racket9-{system}.repo"))
                     f"missing system-specific repo file: {system}"))
       (check-true (directory-exists? (build-path rpm-repo-root "repo")))
       (define repository-content
         (file->string (build-path rpm-repo-root "racket9-openeuler2403.repo")))
       (check-contains repository-content "[cutiedeng-racket-openeuler2403-cached]")
       (check-contains repository-content "/cached/openeuler2403/$basearch")
       (check-contains repository-content "[cutiedeng-racket-openeuler2403-postinstall]")
       (check-contains repository-content "/postinstall/openeuler2403/$basearch")
       (delete-directory/files (build-path rpm-repo-root ".git"))
       (define bash-bin (find-executable-path "bash"))
       (when bash-bin
         (for ([path (in-list (list common-path build-path* srpm-path verify-path))])
           (run-command! 'rpm-spec-script-syntax bash-bin (list "-n" (path-arg path)))
         ) ; end for bash syntax
         (define materialized-spec (build-path tmp "racket9-materialized.spec"))
         (run-command! 'rpm-spec-materialize
                       bash-bin
                       (list "-c"
                             "source \"$1\"; materialize_spec \"$2\" \"$3\" cached 11 fc44 /opt/racket"
                             "package-racket-test"
                             (path-arg common-path)
                             (path-arg spec-path)
                             (path-arg materialized-spec)))
         (define materialized-content (file->string materialized-spec))
         (check-contains materialized-content "%global cache_mode cached")
         (check-contains materialized-content "%global package_release 11")
         (check-contains materialized-content "%global package_system fc44")
         (check-contains materialized-content "%global package_prefix /opt/racket")
         (run-command! 'rpm-spec-script-help bash-bin (list (path-arg build-path*) "--help"))
         (run-command! 'rpm-spec-build-rpm-dry-run
                       bash-bin
                       (list (path-arg build-path*)
                             "--artifact-dir" (path-arg (build-path tmp "artifacts"))
                             "--work-dir" (path-arg (build-path tmp "rpm-work"))
                             "--rpm-system" "openeuler2403"
                             "--rpm-release" "1"
                             "--rpm-arch" "arm64"
                             "--prefix" "/usr"
                             "--dry-run"))
         (run-command! 'rpm-spec-build-srpm-dry-run
                       bash-bin
                       (list (path-arg srpm-path)
                             "--artifact-dir" (path-arg (build-path tmp "artifacts"))
                             "--work-dir" (path-arg (build-path tmp "srpm-work"))
                             "--rpm-system" "openeuler2403"
                             "--rpm-release" "1"
                             "--rpm-arch" "arm64"
                             "--prefix" "/usr"
                             "--dry-run"))
       ) ; end when bash exists
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm-spec writes scaffold

  (test-case "rpm-ci dry-run validates matrix config and writes no workflow"
    (with-temp-dir
     (lambda (tmp)
       (define rpm-repo-root (make-fake-rpm-repo! tmp))
       (define repo-config-path (build-path tmp "rpm-repo-config.rktd"))
       (define ci-config-path (build-path tmp "rpm-ci-config.rktd"))
       (define work-dir (build-path tmp "work"))
       (write-rpm-repo-config! repo-config-path rpm-repo-root)
       (write-rpm-ci-config! ci-config-path)
       (define-values (out err)
         (run-package/success
          (list "--target" "rpm-ci"
                "--prefix" "/usr"
                "--work-dir" (path-arg work-dir)
                "--rpm-repo-config" (path-arg repo-config-path)
                "--rpm-ci-config" (path-arg ci-config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: rpm-ci")
       (check-contains text "RPM CI config:")
       (check-contains text "Would read RPM CI config:")
       (check-contains text "Would generate RPM CI workflow:")
       (check-contains text "Would configure RPM CI target count: 16")
       (check-contains text "fc43 x86_64 postinstall as racket9 on ubuntu-24.04 in fedora:43")
       (check-contains text "fc43 x86_64 cached as racket9 on ubuntu-24.04 in fedora:43")
       (check-contains text "fc44 x86_64 cached as racket9 on ubuntu-24.04 in fedora:44")
       (check-contains text "openeuler2203 aarch64 cached as racket9 on ubuntu-24.04-arm in openeuler/openeuler:22.03-lts")
       (check-not-contains text "racket9-cached")
       (check-contains text "openeuler2203 x86_64 postinstall as racket9 on ubuntu-24.04 in openeuler/openeuler:22.03-lts")
       (check-not-contains text "RPM target system:")
       (check-false (file-exists? (build-path rpm-repo-root ".github" "workflows" "build-rpm.yml")))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm-ci dry-run

  (test-case "deb-spec dry-run generates no files and does not require racket root"
    (with-temp-dir
     (lambda (tmp)
       (define deb-repo-root (make-fake-deb-repo! tmp))
       (define config-path (build-path tmp "deb-repo-config.rktd"))
       (define work-dir (build-path tmp "work"))
       (write-deb-repo-config! config-path deb-repo-root)
       (define-values (out err)
         (run-package/success
          (list "--target" "deb-spec"
                "--work-dir" (path-arg work-dir)
                "--deb-repo-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: deb-spec")
       (check-contains text "DEB repo config:")
       (check-contains text "DEB repo root:")
       (check-contains text "DEB target system: ubuntu2404")
       (check-contains text "DEB package version (cached/default): 9.3.5-1.ubuntu2404.2.cached")
       (check-contains text "DEB package version (postinstall/optional): 9.3.5-1.ubuntu2404.1.postinstall")
       (check-contains text "Would generate DEB scaffold in:")
       (check-false (file-exists? (build-path deb-repo-root "scripts" "build-deb.sh")))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case deb-spec dry-run

  (test-case "deb-spec writes generated scaffold into a temporary deb repository"
    (with-temp-dir
     (lambda (tmp)
       (define deb-repo-root (make-fake-deb-repo! tmp))
       (define config-path (build-path tmp "deb-repo-config.rktd"))
       (write-deb-repo-config! config-path deb-repo-root)
       (define-values (out err)
         (run-package/success
          (list "--target" "deb-spec"
                "--deb-repo-config" (path-arg config-path))))
       (define text (combined-output out err))
       (check-contains text "DEB source archive sha256 from local artifact:")
       (check-contains text "Generated DEB scaffold:")
       (define readme-file (build-path deb-repo-root "README.md"))
       (define common-script (build-path deb-repo-root "scripts" "deb-common.sh"))
       (define build-script (build-path deb-repo-root "scripts" "build-deb.sh"))
       (define verify-script (build-path deb-repo-root "scripts" "verify-deb.sh"))
       (check-true (file-exists? readme-file))
       (check-true (file-exists? common-script))
       (check-true (file-exists? build-script))
       (check-true (file-exists? verify-script))
       (check-contains (file->string readme-file) "not an apt repository")
       (check-contains (file->string common-script) "SOURCE_SHA256='")
       (check-contains (file->string common-script) "find_staged_collects_dir")
       (check-contains (file->string common-script) "write_staged_config")
       (check-contains (file->string common-script) "normalize_staged_system_cache")
       (check-contains (file->string common-script) "runtime-keyed staged system compiled cache")
       (check-contains (file->string common-script) "runtime-keyed staged package compiled cache")
       (check-contains (file->string common-script) "staged compiled cache dependency metadata contains buildroot paths")
       (check-contains (file->string common-script) "rewrite_staged_cache_dep_paths")
       (check-contains (file->string common-script) "pkgs-dir")
       (check-contains (file->string common-script) "racket-compiled-cache.log")
       (check-contains (file->string common-script) "-X \"$collects_dir\" -G \"$config_dir\"")
       (check-contains (file->string common-script) "raco setup --system --no-user --reset-cache -D --no-pkg-deps --no-launcher")
       (check-contains (file->string common-script) "raco setup --system --no-user -D --no-pkg-deps --no-launcher")
       (check-contains (file->string build-script) "dpkg-deb --root-owner-group --build")
       (check-contains (file->string build-script) "RUNTIME_DEPENDS=\"libc6, libedit2, libffi8, libssl3, libsqlite3-0, zlib1g\"")
       (check-contains (file->string build-script) "if [ \"$NORMALIZED_ARCH\" = arm64 ]; then\n  RUNTIME_DEPENDS=\"libc6, libedit2, libffi8, libsqlite3-0, zlib1g\"")
       (check-contains (file->string build-script) "Depends: $RUNTIME_DEPENDS")
       (check-not-contains (file->string build-script) "collects/openssl/libssl.rkt")
       (check-contains (file->string build-script) "$DEBIAN_DIR/postinst")
       (check-contains (file->string build-script) "raco setup --system --no-user --reset-cache -D --no-pkg-deps")
       (check-contains (file->string build-script) "$DEBIAN_DIR/postrm")
       (check-contains (file->string build-script) "Conflicts: $LEGACY_CACHED_PACKAGE_NAME, racket, racket-common")
       (check-contains (file->string build-script) "Replaces: $LEGACY_CACHED_PACKAGE_NAME")
       (check-contains (file->string build-script) "Provides: $LEGACY_CACHED_PACKAGE_NAME (= $DEB_VERSION)")
       (check-not-contains (file->string build-script) "OTHER_RACKET_PACKAGE=")
       (check-contains (file->string build-script) "rm -rf /var/cache/racket/compiled")
       (check-contains (file->string verify-script) "dpkg-deb --field")
       ;; the verifier compares the whole Conflicts field the build script writes
       (check-contains (file->string verify-script)
                       "[ \"$conflicts\" = \"$LEGACY_CACHED_PACKAGE_NAME, racket, racket-common\" ]")
       ;; writer and checker must agree: every relation field the build script
       ;; writes into the control file is the value verify-deb.sh expects
       ;; (release-9.3.34 failed on a Conflicts value changed in one place only)
       (for ([field (in-list '("Conflicts" "Replaces" "Provides"))])
         (define written
           (regexp-match (pregexp (string-append "(?m:^" field ": (.*)$)"))
                         (file->string build-script)))
         (check-true (and written #t) field)
         (when written
           (check-contains (file->string verify-script)
                           (format "[ \"$~a\" = \"~a\" ]" (string-downcase field) (cadr written)))))
       (check-contains (file->string verify-script) "dpkg-deb --ctrl-tarfile")
       (check-contains (file->string verify-script) "DEB postinst does not build the system compiled cache")
       (check-contains (file->string verify-script) "DEB prerm does not delete the system compiled cache")
       (check-contains (file->string verify-script) "DEB does not conflict with the legacy split-name cached package")
       (check-contains (file->string verify-script) "DEB does not replace the legacy split-name cached package")
       (check-contains (file->string verify-script) "DEB does not provide the legacy split-name cached package")
       (check-contains (file->string verify-script) "cached DEB payload does not include runtime-keyed collects cache")
       (check-contains (file->string verify-script) "cached DEB payload does not include runtime-keyed package cache")
       (check-not-contains (file->string verify-script) "OTHER_RACKET_PACKAGE")
       (check-contains (file->string verify-script) "racket compiled cache debug log")
       (check-false (directory-exists? (build-path deb-repo-root "repo")))
       (when (find-executable-path "bash")
         (run-command! 'deb-spec-build-deb-dry-run
                       (find-executable-path "bash")
                       (list (path-arg build-script)
                             "--artifact-dir" (path-arg (build-path tmp "artifacts"))
                             "--work-dir" (path-arg (build-path tmp "work"))
                             "--deb-system" "ubuntu2404"
                             "--deb-release" "1"
                             "--deb-arch" "amd64"
                             "--dry-run"))
         (run-command! 'deb-spec-verify-deb-dry-run
                       (find-executable-path "bash")
                       (list (path-arg verify-script)
                             "--deb" (path-arg (build-path tmp "artifacts" "racket9_9.3.5-1.ubuntu2404.2.cached_amd64.deb"))
                             "--deb-system" "ubuntu2404"
                             "--deb-release" "1"
                             "--deb-arch" "amd64"
                             "--dry-run"))
       ) ; end when bash exists
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case deb-spec writes scaffold

  (test-case "deb-ci dry-run validates matrix config and writes no workflow"
    (with-temp-dir
     (lambda (tmp)
       (define deb-repo-root (make-fake-deb-repo! tmp))
       (define repo-config-path (build-path tmp "deb-repo-config.rktd"))
       (define ci-config-path (build-path tmp "deb-ci-config.rktd"))
       (define work-dir (build-path tmp "work"))
       (write-deb-repo-config! repo-config-path deb-repo-root)
       (write-deb-ci-config! ci-config-path)
       (define-values (out err)
         (run-package/success
          (list "--target" "deb-ci"
                "--work-dir" (path-arg work-dir)
                "--deb-repo-config" (path-arg repo-config-path)
                "--deb-ci-config" (path-arg ci-config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: deb-ci")
       (check-contains text "DEB CI config:")
       (check-contains text "Would read DEB CI config:")
       (check-contains text "Would generate DEB CI workflow:")
       (check-contains text "Would configure DEB CI target count: 6")
       (check-contains text "ubuntu2204 amd64 postinstall as racket9 on ubuntu-24.04 in ubuntu:22.04")
       (check-contains text "ubuntu2204 amd64 cached as racket9 on ubuntu-24.04 in ubuntu:22.04")
       (check-contains text "ubuntu2404 arm64 postinstall as racket9 on ubuntu-24.04-arm in ubuntu:24.04")
       (check-contains text "ubuntu2404 arm64 cached as racket9 on ubuntu-24.04-arm in ubuntu:24.04")
       (check-not-contains text "racket9-cached")
       (check-false (file-exists? (build-path deb-repo-root ".github" "workflows" "build-deb.yml")))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case deb-ci dry-run

  (test-case "deb-ci installs generated workflow into a temporary deb repository"
    (with-temp-dir
     (lambda (tmp)
       (define deb-repo-root (make-fake-deb-repo! tmp))
       (define repo-config-path (build-path tmp "deb-repo-config.rktd"))
       (define ci-config-path (build-path tmp "deb-ci-config.rktd"))
       (write-deb-repo-config! repo-config-path deb-repo-root)
       (write-deb-ci-config! ci-config-path)
       (run-package/success
        (list "--target" "deb-spec"
              "--deb-repo-config" (path-arg repo-config-path)))
       (define-values (out err)
         (run-package/success
          (list "--target" "deb-ci"
                "--deb-repo-config" (path-arg repo-config-path)
                "--deb-ci-config" (path-arg ci-config-path))))
       (define text (combined-output out err))
       (define workflow-path (build-path deb-repo-root ".github" "workflows" "build-deb.yml"))
       (check-contains text "Generated DEB CI workflow:")
       (check-true (file-exists? workflow-path))
       (define workflow-content (file->string workflow-path))
       (check-contains workflow-content "GENERATED DEB PACKAGING METADATA - DO NOT EDIT IN deb-racket.")
       (check-contains workflow-content "name: deb build and release")
       (check-contains workflow-content "debian:12")
       (check-contains workflow-content "ubuntu-24.04-arm")
       (check-contains workflow-content "EXPECTED_DEB_COUNT: 6")
       ;; one build job per system/arch: cached first, then postinstall on its tree
       (check-not-contains workflow-content "cache_mode: '")
       (check-contains workflow-content "package_name: 'racket9'")
       (check-not-contains workflow-content "package_name: 'racket9-cached'")
       (check-contains workflow-content "ubuntu:22.04")
       (check-contains workflow-content "artifact_cached: 'deb-ubuntu2204-amd64-cached'")
       (check-contains workflow-content "artifact_postinstall: 'deb-ubuntu2404-arm64-postinstall'")
       (check-contains workflow-content "--cache-mode cached\n")
       (check-contains workflow-content "--cache-mode postinstall \\\n            --reuse-build")
       (check-contains workflow-content "name: ${{ matrix.artifact_postinstall }}")
       (check-contains workflow-content "apt-get install -y \"${deb_files[0]}\"")
       (check-contains workflow-content "system compiled cache is empty after DEB install")
       (check-contains workflow-content "runtime-keyed collects cache is empty after DEB install")
       (check-contains workflow-content "runtime-keyed package cache is empty after DEB install")
       (check-contains workflow-content "deb-empty-home-ok")
       (check-contains workflow-content "system compiled cache remains after DEB purge")
       (check-contains workflow-content "racket -e '(displayln f\"deb-ci-ok\")'")
       (check-contains workflow-content "racket -e '(require readline/readline) (displayln f\"deb-readline-ok\")'")
       (check-contains workflow-content "GH_REPO: ${{ github.repository }}")
       (check-contains workflow-content "--repo \"$GITHUB_REPOSITORY\"")
       (check-contains workflow-content "Downloaded DEB files")
       (check-contains workflow-content "Release assets before upload")
       (check-contains workflow-content "Release assets after upload")
       (check-contains workflow-content "gh release upload")
       (check-not-contains workflow-content "${ matrix")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case deb-ci workflow install

  (test-case "rpm-ci installs generated workflow into a temporary rpm repository"
    (with-temp-dir
     (lambda (tmp)
       (define rpm-repo-root (make-fake-rpm-repo! tmp))
       (define repo-config-path (build-path tmp "rpm-repo-config.rktd"))
       (define ci-config-path (build-path tmp "rpm-ci-config.rktd"))
       (write-rpm-repo-config! repo-config-path rpm-repo-root)
       (write-rpm-ci-config! ci-config-path)
       (define-values (out err)
         (run-package/success
          (list "--target" "rpm-ci"
                "--prefix" "/usr"
                "--rpm-repo-config" (path-arg repo-config-path)
                "--rpm-ci-config" (path-arg ci-config-path))))
       (define text (combined-output out err))
       (define workflow-path (build-path rpm-repo-root ".github" "workflows" "build-rpm.yml"))
       (check-contains text "Generated RPM CI workflow:")
       (check-true (file-exists? workflow-path))
       (define workflow-content (file->string workflow-path))
       (check-contains workflow-content "GENERATED RPM PACKAGING METADATA - DO NOT EDIT IN rpm-racket.")
       (check-contains workflow-content "name: rpm build and release")
       (check-contains workflow-content "test-rpm-transactions:")
       (check-contains workflow-content "actions/checkout@v6")
       (check-contains workflow-content "actions/upload-artifact@v6")
       (check-contains workflow-content "actions/download-artifact@v6")
       (check-contains workflow-content "actions/upload-pages-artifact@v4")
       (check-contains workflow-content "actions/deploy-pages@v4")
       (check-contains workflow-content "Install RPM transaction dependencies")
       (check-contains workflow-content "$pm -y install createrepo_c findutils rpm-build")
       (check-true
        (< (literal-position workflow-content
                             "$pm -y install createrepo_c findutils rpm-build")
           (literal-position workflow-content
                             "postinstall_rpm=$(find"))
        "RPM transaction dependencies must be installed before the first find")
       (check-contains workflow-content "Rebuild concrete SRPM")
       (check-contains workflow-content "rpmbuild --rebuild")
       (check-contains workflow-content "openeuler2203")
       (check-contains workflow-content "openeuler/openeuler:24.03-lts")
       (check-contains workflow-content "fedora:43")
       (check-contains workflow-content "fedora:44")
       (check-contains workflow-content "EXPECTED_RPM_COUNT: 16")
       ;; one build job per system/arch: cached first, then postinstall on its tree
       (check-not-contains workflow-content "cache_mode: '")
       (check-contains workflow-content "artifact_postinstall: 'rpm-openeuler2403-aarch64-postinstall'")
       (check-contains workflow-content "--cache-mode cached \\\n            --rpmbuild-arg --noclean")
       (check-contains workflow-content "--cache-mode postinstall \\\n            --reuse-build")
       (check-contains workflow-content "name: ${{ matrix.artifact_postinstall }}")
       (check-contains workflow-content "Compare the postinstall SRPM with the cached one")
       (check-contains workflow-content "if: ${{ matrix.id == 'el9-x86_64' }}")
       (check-contains workflow-content "dnf-command(config-manager)")
       (check-contains workflow-content "config-manager --set-enabled crb")
       (check-contains workflow-content "package_name: 'racket9'")
       (check-not-contains workflow-content "package_name: 'racket9-cached'")
       (check-contains workflow-content "artifact_cached: 'rpm-openeuler2403-aarch64-cached'")
       (check-contains workflow-content "install_local_rpms \"${rpm_files[0]}\"")
       (check-contains workflow-content "install_local_rpms \"$postinstall_rpm\"")
       (check-not-contains workflow-content "$pm -y install \"$postinstall_rpm\"")
       (check-contains workflow-content "rpm -qa | grep -Ei")
       (check-contains workflow-content "selected compiled cache is empty after RPM install")
       (check-contains workflow-content "runtime-keyed collects cache is empty after RPM install")
       (check-contains workflow-content "runtime-keyed package cache is empty after RPM install")
       (check-contains workflow-content "rpm-empty-home-ok")
       (check-contains workflow-content "dynamic compiled cache remains after RPM erase")
       (check-contains workflow-content "immutable compiled cache remains after RPM erase")
       (check-contains workflow-content "rpm -V \"$PACKAGE_NAME\"")
       (check-contains workflow-content "--enablerepo=racket-transaction-postinstall --refresh distro-sync")
       (check-contains workflow-content "rpm -Uvh --replacepkgs")
       (check-contains workflow-content "cached reinstall left stale dynamic cache")
       (check-contains workflow-content "postinstall transaction created a root addon tree")
       (check-contains workflow-content "postinstall transaction created a HOME addon tree")
       (check-contains workflow-content "postinstall transaction created a root compiled cache")
       (check-contains workflow-content "postinstall transaction created a user compiled cache")
       (check-contains workflow-content "Downloaded RPM files")
       (check-contains workflow-content "Release assets before upload")
       (check-contains workflow-content "Release assets after upload")
       (check-contains workflow-content "Deleting stale release asset")
       (check-contains workflow-content "Immutable release tag")
       (check-contains workflow-content "Build system-isolated channel repositories")
       (check-contains workflow-content "Pages repository must contain metadata only")
       (check-contains workflow-content "diff -u \"$expected_assets\" \"$actual_assets\"")
       (check-contains workflow-content "GH_REPO: ${{ github.repository }}")
       (check-contains workflow-content "--repo \"$GITHUB_REPOSITORY\"")
       (check-contains workflow-content "racket -e '(displayln f\"rpm-ci-ok\")'")
       (check-contains workflow-content "racket -e '(require readline/readline) (displayln f\"rpm-readline-ok\")'")
       (check-contains workflow-content "gh release upload")
       (check-not-contains workflow-content "${ matrix")
       (check-false (directory-exists? (build-path rpm-repo-root "repo")))
       (check-false (file-exists? (build-path rpm-repo-root "racket9.repo")))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm-ci workflow install

  (test-case "rpm-ci rejects generic openeuler system in matrix config"
    (with-temp-dir
     (lambda (tmp)
       (define rpm-repo-root (make-fake-rpm-repo! tmp))
       (define repo-config-path (build-path tmp "rpm-repo-config.rktd"))
       (define ci-config-path (build-path tmp "rpm-ci-config.rktd"))
       (write-rpm-repo-config! repo-config-path rpm-repo-root)
       (write-invalid-rpm-ci-config! ci-config-path)
       (define-values (exit-code out err)
         (run-package
          (list "--target" "rpm-ci"
                "--prefix" "/usr"
                "--rpm-repo-config" (path-arg repo-config-path)
                "--rpm-ci-config" (path-arg ci-config-path)
                "--dry-run")))
       (check-not-equal? exit-code 0)
       (check-contains (combined-output out err)
                       "--rpm-system must be one of el9, fc40, fc41, fc43, fc44, openeuler2203, openeuler2403")
       (check-false (file-exists? (build-path rpm-repo-root ".github" "workflows" "build-rpm.yml")))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm-ci generic openeuler

  (test-case "windows-portable-ci dry-run validates config and writes no workflow"
    (with-temp-dir
     (lambda (tmp)
       (define windows-repo-root (make-fake-windows-repo! tmp))
       (define ci-config-path (build-path tmp "windows-ci-config.rktd"))
       (define work-dir (build-path tmp "work"))
       (write-windows-ci-config! ci-config-path windows-repo-root #:publish-release? #f)
       (define-values (out err)
         (run-package/success
          (list "--target" "windows-portable-ci"
                "--work-dir" (path-arg work-dir)
                "--windows-ci-config" (path-arg ci-config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: windows-portable-ci")
       (check-contains text "Windows CI config:")
       (check-contains text "Windows CI repo root:")
       (check-contains text "Would read Windows CI config:")
       (check-contains text "Would generate Windows portable README:")
       (check-contains text "Would generate Windows portable CI workflow:")
       (check-contains text "Would configure Windows runner: windows-2022")
       (check-contains text "Would configure Windows portable zip: racket9-9.3.5.2-windows-x86_64.zip")
       (check-contains text "Would configure Windows Inno installer: racket9-9.3.5.2-windows-x86_64-setup.exe")
       (check-contains text "Would configure Windows cached Inno installer: racket9-9.3.5.2-windows-x86_64-setup-cached.exe")
       (check-contains text "Would configure Windows cached portable zip: racket9-9.3.5.2-windows-x86_64-cached.zip")
       (check-contains text "Would publish Windows release asset: no")
       (check-false (file-exists? (build-path windows-repo-root "README.md")))
       (check-false (file-exists? (build-path windows-repo-root ".github" "workflows" "build-windows-portable.yml")))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case windows portable ci dry-run

  (test-case "windows-portable-ci builds an arm64 target with the aarch64 zig"
    (with-temp-dir
     (lambda (tmp)
       (define windows-repo-root (make-fake-windows-repo! tmp))
       (define ci-config-path (build-path tmp "windows-ci-config.rktd"))
       (write-windows-ci-config! ci-config-path windows-repo-root #:publish-release? #f)
       (define text (file->string ci-config-path))
       (define with-arm64
         (string-replace text
                         "(inno-arch . \"x64compatible\"))))"
                         "(inno-arch . \"x64compatible\"))
                          #hash((arch . \"arm64\")
                                (runner . \"windows-11-arm\")
                                (msvc-arch . \"arm64\")
                                (inno-arch . \"arm64\"))))"))
       (check-not-equal? with-arm64 text)
       (call-with-output-file ci-config-path #:exists 'truncate
         (lambda (o) (write-string with-arm64 o)))
       (define-values (exit-code out err)
         (run-package (list "--target" "windows-portable-ci"
                            "--windows-ci-config" (path-arg ci-config-path))))
       (check-equal? exit-code 0 (combined-output out err))
       (define workflow-content
         (file->string (build-path windows-repo-root ".github" "workflows" "build-windows-portable.yml")))
       ;; each job installs the zig build for its own architecture, with its own pin
       (check-contains workflow-content "runs-on: windows-11-arm")
       (check-contains workflow-content "zig-aarch64-windows-$ver.zip")
       (check-contains workflow-content "$sha = \"4789895bdb1e312a2ea73b2a7c0a0cc8d2ab62ba6976e834a7c54cf443377c15\"")
       (check-contains workflow-content "zig\\zig-aarch64-windows-$ver")
       (check-contains workflow-content "zig-x86_64-windows-$ver.zip")
       (check-contains workflow-content "$sha = \"b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e\"")
       (check-false (string-contains? workflow-content "llvm-mingw"))
       (check-false (string-contains? workflow-content "librktcrypto.dll"))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case windows portable ci arm64 target

  (test-case "windows-portable-ci rejects an msvc-arch for another architecture"
    (with-temp-dir
     (lambda (tmp)
       (define windows-repo-root (make-fake-windows-repo! tmp))
       (define ci-config-path (build-path tmp "windows-ci-config.rktd"))
       (write-windows-ci-config! ci-config-path windows-repo-root #:publish-release? #f)
       (define text (file->string ci-config-path))
       (define cross
         (string-replace text
                         "(msvc-arch . \"x64\")\n                                (inno-arch"
                         "(msvc-arch . \"x64_arm64\")\n                                (inno-arch"))
       (check-not-equal? cross text)
       (call-with-output-file ci-config-path #:exists 'truncate
         (lambda (o) (write-string cross o)))
       (define-values (exit-code out err)
         (run-package (list "--target" "windows-portable-ci"
                            "--windows-ci-config" (path-arg ci-config-path)
                            "--dry-run")))
       (check-not-equal? exit-code 0)
       (check-contains (combined-output out err)
                       "windows target x86_64 msvc-arch x64_arm64: librktcrypto is only built for x64 or x86_amd64")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case windows portable ci rejects cross msvc-arch

  (test-case "windows-portable-ci installs generated workflow into configured repository"
    (with-temp-dir
     (lambda (tmp)
       (define windows-repo-root (make-fake-windows-repo! tmp))
       (define ci-config-path (build-path tmp "windows-ci-config.rktd"))
       (write-windows-ci-config! ci-config-path windows-repo-root #:publish-release? #t)
       (define-values (out err)
         (run-package/success
          (list "--target" "windows-portable-ci"
                "--windows-ci-config" (path-arg ci-config-path))))
       (define text (combined-output out err))
       (define readme-file (build-path windows-repo-root "README.md"))
       (define workflow-path (build-path windows-repo-root ".github" "workflows" "build-windows-portable.yml"))
       (check-contains text "Windows source archive sha256 from local artifact:")
       (check-contains text "Generated Windows portable README:")
       (check-contains text "Generated Windows portable CI workflow:")
       (check-true (file-exists? readme-file))
       (check-true (file-exists? workflow-path))
       (check-contains (file->string readme-file) "GENERATED WINDOWS PORTABLE PACKAGING METADATA - DO NOT EDIT.")
       (check-contains (file->string readme-file) "build-windows-portable.yml")
       (check-contains (file->string readme-file) "racket9-9.3.5.2-windows-x86_64.zip")
       (check-contains (file->string readme-file) "racket9-9.3.5.2-windows-x86_64-setup.exe")
       (check-contains (file->string readme-file) "racket9-9.3.5.2-windows-x86_64-setup-cached.exe")
       (check-contains (file->string readme-file) "racket9-9.3.5.2-windows-x86_64-cached.zip")
       (check-contains (file->string readme-file) "/CACHEPATH")
       (check-contains (file->string readme-file) "Release asset publishing is enabled")
       (check-contains (file->string readme-file) "CutieDeng/racket")
       (check-contains (file->string readme-file) "WINDOWS_RELEASE_TOKEN")
       (define workflow-content (file->string workflow-path))
       (check-contains workflow-content "GENERATED WINDOWS PORTABLE PACKAGING METADATA - DO NOT EDIT.")
       (check-contains workflow-content "name: windows portable build")
       (check-contains workflow-content "runs-on: windows-2022")
       (check-contains workflow-content "SOURCE_URL: 'https://github.com/CutieDeng/racket/releases/download/v9.3.5/racket-minimal-9.3.5-src.tgz'")
       (check-contains workflow-content "SOURCE_SHA256: '")
       (check-contains workflow-content "ZIP_NAME: 'racket9-9.3.5.2-windows-x86_64.zip'")
       (check-contains workflow-content "EXE_NAME: 'racket9-9.3.5.2-windows-x86_64-setup.exe'")
       (check-contains workflow-content "CACHED_EXE_NAME: 'racket9-9.3.5.2-windows-x86_64-setup-cached.exe'")
       (check-contains workflow-content "CACHED_ZIP_NAME: 'racket9-9.3.5.2-windows-x86_64-cached.zip'")
       (check-contains workflow-content "NMAKE_TARGET: 'plain-install'")
       (check-contains workflow-content "dir src\\Makefile.nt")
       (check-contains workflow-content "dir src\\buildmain.zuo")
       (check-contains workflow-content "call src\\winfig.bat")
       (check-contains workflow-content "if not exist Makefile")
       (check-contains workflow-content "winfig.bat did not create Makefile")
       (check-not-contains workflow-content "call src\\winfig.bat %MSVC_ARCH%")
       (check-contains workflow-content "Expected install layout directory but found non-directory")
       (check-contains workflow-content "call :RunNmake all")
       (check-contains workflow-content "call :RunNmake %NMAKE_TARGET%")
       (check-contains workflow-content "nmake /f Makefile %* JOBS=%BUILD_JOBS%")
       (check-contains workflow-content "Known Racket CS DLL files after failed nmake")
       (check-contains workflow-content "New-Item -ItemType Directory -Force $portableRoot")
       (check-contains workflow-content "foreach ($name in @(\"collects\", \"etc\", \"lib\", \"share\", \"include\", \"doc\"))")
       (check-contains workflow-content "required portable runtime path missing")
       (check-not-contains workflow-content "Copy-Item -Recurse -Force $packageRoot $portableRoot")
       (check-contains workflow-content "raco.cmd")
       (check-contains workflow-content "-N raco -l- raco")
       (check-contains workflow-content "raco package listing failed")
       (check-contains workflow-content "Compress-Archive")
       (check-contains workflow-content "choco install innosetup")
       (check-contains workflow-content "Build Inno Setup installer")
       (check-contains workflow-content "ISCC.exe")
       (check-contains workflow-content "/CACHEPATH")
       (check-contains workflow-content "raco setup --system --no-user --reset-cache -D --no-pkg-deps")
       (check-contains workflow-content "RegDeleteKeyIncludingSubkeys")
       (check-contains workflow-content "artifacts/*.exe")
       (check-contains workflow-content "windows-portable-ok")
       ;; librktcrypto is built by nmake itself with a pinned zig, before nmake;
       ;; the separate llvm-mingw DLL build is gone
       (check-contains workflow-content "Install zig (builds librktcrypto into the Racket DLL)")
       (check-contains workflow-content "$ver = \"0.17.1\"")
       (check-contains workflow-content "$sha = \"b03f477a1943673e02aca0f570e8030dffd536ce1f45cbc4d3326ec31159562e\"")
       (check-contains workflow-content "zig archive sha256 mismatch")
       (check-contains workflow-content "\"RKTCRYPTO_ZIG=$zig\" | Out-File -FilePath $env:GITHUB_ENV")
       (check-true (regexp-match? #rx"Install zig [(]builds librktcrypto.*Build Racket with nmake"
                                  workflow-content))
       (check-false (string-contains? workflow-content "llvm-mingw"))
       (check-false (string-contains? workflow-content "librktcrypto.dll"))
       ;; racket/crypto loads and computes on the assembled tree
       (check-contains workflow-content "(digest-bytes (quote sha256) #\"abc\")")
       (check-contains workflow-content "windows-crypto-ok")
       (check-contains workflow-content "Windows racket/crypto smoke failed with exit")
       ;; hard TLS smoke on the assembled portable tree
       (check-contains workflow-content "ssl-available?")
       (check-contains workflow-content "(ssl-connect \"example.com\" 443 (quote secure))")
       (check-contains workflow-content "windows-tls-ok")
       (check-contains workflow-content "Windows TLS smoke failed with exit")
       (check-contains workflow-content "actions/upload-artifact@v6")
       (check-contains workflow-content "actions/download-artifact@v6")
       (check-contains workflow-content "GH_TOKEN: ${{ secrets.WINDOWS_RELEASE_TOKEN }}")
       (check-contains workflow-content "gh release upload \"$RELEASE_TAG\" -R \"$RELEASE_REPO\"")
       ;; x86_64 is the only Windows build job
       (check-contains workflow-content "build-windows-x86_64:")
       (check-false (string-contains? workflow-content "build-windows-arm64"))
       ;; candidates build on the rc branch; publishing stays on main
       (check-contains workflow-content "    branches:\n      - main\n      - rc\n")
       ;; a push that only touches release notes does not rebuild or re-upload
       (check-contains workflow-content "    paths-ignore:\n      - 'release-notes/**'\n      - '.github/workflows/release-notes.yml'\n  workflow_dispatch:\n")
       (check-contains workflow-content "  publish-windows-portable:\n    needs: [build-windows-x86_64]\n    if: github.ref == 'refs/heads/main'\n")
       (check-contains workflow-content "publish-windows-portable:")
       (check-false (string-contains? workflow-content "windows-11-arm"))
       (check-contains workflow-content "MSVC_ARCH: 'x64'")
       ;; x86_64 artifact names
       (check-contains workflow-content "ZIP_NAME: 'racket9-9.3.5.2-windows-x86_64.zip'")
       (check-contains workflow-content "EXE_NAME: 'racket9-9.3.5.2-windows-x86_64-setup.exe'")
       (check-contains workflow-content "CACHED_EXE_NAME: 'racket9-9.3.5.2-windows-x86_64-setup-cached.exe'")
       (check-contains workflow-content "racket-installer-cached.iss")
       (check-contains workflow-content "EXPECTED_EXES: '2'")
       (check-contains workflow-content "EXPECTED_ZIPS: '2'")
       (check-contains workflow-content "Build cached portable zip (in-tree compiled)")
       (check-contains workflow-content "ArchitecturesAllowed=x64compatible")
       (check-contains workflow-content "needs: [build-windows-x86_64]")
       (check-contains workflow-content "pattern: 'windows-*'")
       (check-contains workflow-content "merge-multiple: true")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case windows portable ci workflow install

  (test-case "rpm plus rpm-repo dry-run uses planned rpm output and writes no repo files"
    (with-temp-dir
     (lambda (tmp)
       (define rpm-repo-root (make-fake-rpm-repo! tmp))
       (define config-path (build-path tmp "rpm-repo-config.rktd"))
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (write-rpm-repo-config! config-path rpm-repo-root)
       (define-values (out err)
         (run-package/success
          (list "--target" "rpm"
                "--target" "rpm-repo"
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--rpm-system" "openeuler2403"
                "--rpm-release" "1"
                "--rpm-arch" "arm64"
                "--rpm-repo-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: rpm, rpm-repo")
       (check-contains text "RPM target arch: aarch64")
       (check-contains text "RPM target system: openeuler2403")
       (check-contains text "RPM repo config:")
       (check-contains text "RPM repo root:")
       (check-contains text "RPM package version: 9.3.5")
       (check-contains text "RPM package release base: 1")
       (check-contains text "RPM package release (cached/default): 1.2.cached.openeuler2403")
       (check-contains text "RPM repo package: racket9-9.3.5-1.2.cached.openeuler2403.aarch64.rpm")
       (check-contains text "RPM repo package: racket9-9.3.5-1.1.postinstall.openeuler2403.aarch64.rpm")
       (check-contains text "RPM repo channel: cached")
       (check-contains text "RPM repo channel: postinstall")
       (check-contains text "repo/cached/openeuler2403/aarch64/Packages")
       (check-contains text "repo/postinstall/openeuler2403/aarch64/Packages")
       (check-contains text "RPM repo sha256: <dry-run: artifact not built>")
       (check-contains text "Would update RPM repo from planned rpm output")
       (check-contains text "Would copy RPM into repo:")
       (check-contains text "Would run createrepo_c --update")
       (check-false (file-exists? (build-path rpm-repo-root "racket9.repo")))
       (check-false (directory-exists? (build-path rpm-repo-root "repo")))
       (check-false (directory-exists? artifact-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case rpm plus rpm-repo dry-run

  (test-case "formula-version override drives apt package version"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (define-values (out err)
         (run-package/success
          (list "--target" "apt"
                "--racket-root" (path-arg racket-root)
                "--formula-version" "9.3.5.1"
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Formula/package version: 9.3.5.1")
       (check-contains text "Racket source version: 9.3.5")
       (check-contains text "racket9_9.3.5.1-1_amd64.deb")
       (check-false (directory-exists? artifact-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case formula-version override apt

  (test-case "apt-release dry-run validates an existing deb and does not read token"
    (with-temp-dir
     (lambda (tmp)
       (define artifact-dir (build-path tmp "artifacts"))
       (define deb-name "racket9_9.3.5-1_amd64.deb")
       (define deb-path (build-path artifact-dir deb-name))
       (define config-path (build-path tmp "apt-release-config.rktd"))
       (make-fake-deb! deb-path)
       (write-apt-release-config! config-path deb-name)
       (define-values (out err)
         (run-package/success
          (list "--target" "apt-release"
                "--artifact-dir" (path-arg artifact-dir)
                "--apt-release-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: apt-release")
       (check-contains text "Validated .deb:")
       (check-contains text "Would upload apt release asset from")
       (check-not-contains text "read-github-token")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case apt-release existing deb dry-run

  (test-case "apt plus apt-release dry-run uses planned apt output"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (define deb-name "racket9_9.3.5.2-1_amd64.deb")
       (define config-path (build-path tmp "apt-release-config.rktd"))
       (write-apt-release-config! config-path deb-name)
       (define-values (out err)
         (run-package/success
          (list "--target" "apt"
                "--target" "apt-release"
                "--racket-root" (path-arg racket-root)
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--apt-release-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: apt, apt-release")
       (check-contains text "APT package:")
       (check-contains text "APT release sha256: <dry-run: artifact not built>")
       (check-contains text "Would upload apt release asset from planned apt output")
       (check-false (directory-exists? artifact-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case apt plus apt-release dry-run

  (test-case "apt-release derives tag and asset from formula-version"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (define config-path (build-path tmp "apt-release-config.rktd"))
       (write-derived-apt-release-config! config-path)
       (define-values (out err)
         (run-package/success
          (list "--target" "apt"
                "--target" "apt-release"
                "--racket-root" (path-arg racket-root)
                "--formula-version" "9.3.5.1"
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--apt-release-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "APT package:")
       (check-contains text "racket9_9.3.5.1-1_amd64.deb")
       (check-contains text "APT release tag: v9.3.5")
       (check-contains text "APT release asset: racket9_9.3.5.1-1_amd64.deb")
       (check-contains text "Would upload apt release asset from planned apt output")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case apt release derives formula-version

  (test-case "source-release dry-run validates an existing tgz without racket root"
    (with-temp-dir
     (lambda (tmp)
       (define artifact-dir (build-path tmp "artifacts"))
       (define asset-name "racket-minimal-9.3.5-src.tgz")
       (define config-path (build-path tmp "source-release-config.rktd"))
       (write-text! (build-path artifact-dir asset-name) "source archive")
       (write-source-release-config! config-path asset-name)
       (define-values (out err)
         (run-package/success
          (list "--target" "source-release"
                "--artifact-dir" (path-arg artifact-dir)
                "--source-release-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: source-release")
       (check-contains text "Would upload source release asset from")
       (check-not-contains text "Racket root:")
       (check-not-contains text "read-github-token")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case source-release upload-only dry-run

  (test-case "brew plus source-release dry-run uses planned brew output"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (define tap-dir (make-fake-homebrew-tap! tmp))
       (define asset-name "racket-minimal-9.3.5-src.tgz")
       (define config-path (build-path tmp "source-release-config.rktd"))
       (write-source-release-config! config-path asset-name)
       (define-values (out err)
         (run-package/success
          (list "--target" "brew"
                "--target" "source-release"
                "--racket-root" (path-arg racket-root)
                "--homebrew-tap" (path-arg tap-dir)
                "--bottle-root-url" "https://github.com/CutieDeng/homebrew-racket/releases/download/v9.3.5"
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--source-release-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: brew, source-release")
       (check-contains text "Would stage brew source directory:")
       (check-contains text "Would create brew source tgz:")
       (check-contains text "Would set Formula source URL:")
       (check-contains text "Would update brew formula:")
       (check-contains text "Source release sha256: <dry-run: artifact not built>")
       (check-contains text "Would upload source release asset from planned brew output")
       (check-false (directory-exists? artifact-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case brew plus source-release dry-run

  (test-case "brew within-docs dry-run reports optional docs package group"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define artifact-dir (build-path tmp "artifacts"))
       (define work-dir (build-path tmp "work"))
       (define tap-dir (make-fake-homebrew-tap! tmp))
       (define-values (out err)
         (run-package/success
          (list "--target" "brew"
                "--racket-root" (path-arg racket-root)
                "--homebrew-tap" (path-arg tap-dir)
                "--bottle-root-url" "https://github.com/CutieDeng/homebrew-racket/releases/download/v9.3.5"
                "--artifact-dir" (path-arg artifact-dir)
                "--work-dir" (path-arg work-dir)
                "--within-docs"
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: brew")
       (check-contains text "Brew docs: enabled")
       (check-contains text "Would include brew docs: yes")
       (check-false (directory-exists? artifact-dir))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case brew within-docs dry-run

  (test-case "brew-ci accepts release tag independent of formula-version"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define tap-dir (make-fake-homebrew-tap! tmp))
       (define config-path (build-path tmp "brew-ci-config.rktd"))
       (define work-dir (build-path tmp "work"))
       (write-brew-ci-config! config-path)
       (define-values (out err)
         (run-package/success
          (list "--target" "brew-ci"
                "--racket-root" (path-arg racket-root)
                "--formula-version" "9.3.5"
                "--homebrew-tap" (path-arg tap-dir)
                "--bottle-root-url" "https://github.com/CutieDeng/homebrew-racket/releases/download/v9.3.5"
                "--work-dir" (path-arg work-dir)
                "--brew-ci-config" (path-arg config-path))))
       (define publish-yml (build-path tap-dir ".github" "workflows" "publish.yml"))
       (check-contains (combined-output out err) "Formula/package version: 9.3.5")
       (check-contains (file->string publish-yml) "RELEASE_TAG: v9.3.5")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case brew ci independent release tag

  (test-case "brew-ci dry-run validates tap config and writes no workflows"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define tap-dir (make-fake-homebrew-tap! tmp))
       (define config-path (build-path tmp "brew-ci-config.rktd"))
       (define work-dir (build-path tmp "work"))
       (write-brew-ci-config! config-path)
       (define-values (out err)
         (run-package/success
          (list "--target" "brew-ci"
                "--racket-root" (path-arg racket-root)
                "--homebrew-tap" (path-arg tap-dir)
                "--bottle-root-url" "https://github.com/CutieDeng/homebrew-racket/releases/download/v9.3.5"
                "--work-dir" (path-arg work-dir)
                "--brew-ci-config" (path-arg config-path)
                "--dry-run")))
       (define text (combined-output out err))
       (check-contains text "Targets: brew-ci")
       (check-contains text "Would read brew CI config:")
       (check-contains text "Would configure bottle runner count: 3")
       (check-contains text "ubuntu-24.04-arm in ghcr.io/homebrew/brew:main")
       (check-contains text "Would validate brew CI workflow YAML with:")
       (check-false (file-exists? (build-path tap-dir ".github" "workflows" "tests.yml")))
       (check-false (file-exists? (build-path tap-dir ".github" "workflows" "publish.yml")))
       (check-false (directory-exists? work-dir))
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case brew-ci dry-run

  (test-case "brew-ci installs generated workflows into a temporary tap"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define tap-dir (make-fake-homebrew-tap! tmp))
       (define config-path (build-path tmp "brew-ci-config.rktd"))
       (define work-dir (build-path tmp "work"))
       (write-brew-ci-config! config-path)
       (define-values (out err)
         (run-package/success
          (list "--target" "brew-ci"
                "--racket-root" (path-arg racket-root)
                "--homebrew-tap" (path-arg tap-dir)
                "--bottle-root-url" "https://github.com/CutieDeng/homebrew-racket/releases/download/v9.3.5"
                "--work-dir" (path-arg work-dir)
                "--brew-ci-config" (path-arg config-path))))
       (define text (combined-output out err))
       (define tests-yml (build-path tap-dir ".github" "workflows" "tests.yml"))
       (define publish-yml (build-path tap-dir ".github" "workflows" "publish.yml"))
       (check-contains text "Installed brew CI workflow:")
       (check-true (file-exists? tests-yml))
       (check-true (file-exists? publish-yml))
       (check-contains (file->string tests-yml) "ubuntu-24.04-arm")
       (check-contains (file->string tests-yml) "if-no-files-found: error")
       (check-contains (file->string publish-yml) "URI.decode_www_form_component")
       (check-contains (file->string publish-yml) "\"[skip ci]\"")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case brew-ci workflow install

  (test-case "combined apt release rejects mismatched asset names"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (define config-path (build-path tmp "apt-release-config.rktd"))
       (write-apt-release-config! config-path "old-racket9.deb")
       (define-values (exit-code out err)
         (run-package
          (list "--target" "apt"
                "--target" "apt-release"
                "--racket-root" (path-arg racket-root)
                "--artifact-dir" (path-arg (build-path tmp "artifacts"))
                "--work-dir" (path-arg (build-path tmp "work"))
                "--apt-release-config" (path-arg config-path)
                "--dry-run")))
       (check-not-equal? exit-code 0)
       (check-contains (combined-output out err) "does not match apt output")
      ) ; end lambda temp dir
    ) ; end with-temp-dir
  ) ; end test-case mismatch guard
) ; end module+ test

;; --http-client curl must deliver the same (status, headers, body) view as
;; the net/url transport.  A local plain-HTTP echo server stands in for
;; GitHub; curl absent on PATH skips the comparison.
(module+ test
  (require racket/tcp net/url)
  (define package-racket-module `(file ,(path->string (build-path package-root "package-racket.rkt"))))
  (define (echo-server-start)
    (define listener (tcp-listen 0 4 #t "127.0.0.1"))
    (define-values (_h port _rh _rp) (tcp-addresses listener #t))
    (define worker
      (thread
       (lambda ()
         (let loop ()
           (define-values (in out) (tcp-accept listener))
           (thread
            (lambda ()
              (define request-line (read-line in 'return-linefeed))
              (define headers
                (let hloop ([acc '()])
                  (define line (read-line in 'return-linefeed))
                  (if (or (eof-object? line) (string=? line ""))
                      (reverse acc)
                      (hloop (cons line acc)))))
              (define length
                (for/or ([h (in-list headers)])
                  (define m (regexp-match #px"^(?i:content-length):[ \t]*([0-9]+)$" h))
                  (and m (string->number (cadr m)))))
              (define body (if length (read-bytes length in) #""))
              (define wanted (filter (lambda (h) (regexp-match? #px"^(?i:x-probe|content-type):" h)) headers))
              (define reply
                (string->bytes/utf-8
                 (string-append request-line "\n"
                                (string-join (sort wanted string<?) "\n") "\n"
                                (number->string (bytes-length body)) "\n")))
              (write-bytes #"HTTP/1.1 201 Created\r\n" out)
              (write-bytes #"X-Echo: yes\r\n" out)
              (write-bytes (string->bytes/utf-8 f"Content-Length: {(bytes-length reply)}\r\n") out)
              (write-bytes #"\r\n" out)
              (write-bytes reply out)
              (close-output-port out)
              (close-input-port in)))
           (loop)))))
    (values port (lambda () (kill-thread worker) (tcp-close listener))))

  (test-case "curl transport matches the net/url transport"
    (cond
      [(not (find-executable-path "curl"))
       (printf "curl not on PATH; skipping transport comparison\n")]
      [else
       (dynamic-require package-racket-module #f)
       (define ns (module->namespace package-racket-module))
       (define github-response-port (eval 'github-response-port ns))
       (define read-response (eval 'read-github-impure-response! ns))
       (define current-http-client (eval 'current-http-client ns))
       (define-values (port stop) (echo-server-start))
       (dynamic-wind
         void
         (lambda ()
           (define (exchange client method body)
             (parameterize ([current-http-client client])
               (define url (string->url f"http://127.0.0.1:{port}/repos/x/y/assets?name=a%20b.tgz"))
               (define headers (list "X-Probe: one" "Content-Type: application/octet-stream" "User-Agent: package-racket-test"))
               (define p (github-response-port method url headers body))
               (define-values (status header-lines body-port) (read-response 'test p))
               (define text (port->string body-port))
               (close-input-port body-port)
               (list status
                     (sort (filter (lambda (h) (regexp-match? #rx#"^(?i:x-echo|content-length):" h)) header-lines) bytes<?)
                     text)))
           (define big (make-bytes 300000 (char->integer #\z)))
           (for ([method+body (in-list (list (list "GET" #f) (list "DELETE" #f) (list "POST" #"abc") (list "POST" big)))])
             (define via-racket (apply exchange 'racket method+body))
             (define via-curl (apply exchange 'curl method+body))
             (check-equal? via-curl via-racket (car method+body))
             (check-equal? (car via-curl) #"HTTP/1.1 201 Created")
             (check-regexp-match #rx"^(GET|DELETE|POST) /repos/x/y/assets[?]name=a([+]|%20)b.tgz HTTP/1.1\n" (caddr via-curl))))
         stop)]))
  ) ; end module+ test transport

(module+ test
  (test-case "brew refuses a racket root without pb boot files"
    (with-temp-dir
     (lambda (tmp)
       (define racket-root (make-fake-racket-root! tmp))
       (delete-file (build-path racket-root "racket" "src" "ChezScheme" "boot" "pb" "petite.boot"))
       (define tap (make-fake-homebrew-tap! tmp))
       (define-values (exit-code out err)
         (run-package (list "--target" "brew" "--dry-run"
                            "--racket-root" (path-arg racket-root)
                            "--homebrew-tap" (path-arg tap)
                            "--bottle-root-url" "https://example.invalid/bottles"
                            "--artifact-dir" (path-arg (build-path tmp "artifacts")))))
       (check-equal? exit-code 1)
       (check-contains err "racket-root has no pb boot files")
       (check-contains err "make pb-fetch")
       (check-contains err "boot/pb/petite.boot"))))
  ) ; end module+ test pb guard
