;;; test/examples-test.el --- validate test/pele-examples.org end to end -*- lexical-binding: t; -*-

;; Renders every official pele example through the three Emacs paths:
;;   1. live preview (persistent server + overlays)
;;   2. HTML export  (raw SVG embedded inline)
;;   3. LaTeX export (vector PDF + \includegraphics)
;;
;; Pass criteria: 58 diagrams painted as images, 0 errors, 58 inline SVGs
;; in the HTML, 58 \includegraphics in the .tex, 58 PDFs on disk.
;;
;;   emacs --batch -L . -l test/examples-test.el

(require 'cl-lib)
(require 'subr-x)

(defvar ob-pele--repo
  (file-name-directory
   (directory-file-name (file-name-directory load-file-name))))

(add-to-list 'load-path ob-pele--repo)
(setq ob-pele-script (expand-file-name "bin/pele-render.mjs" ob-pele--repo))

(require 'ob-pele)
(require 'org)
(require 'ox-html)
(require 'ox-latex)

(setq org-confirm-babel-evaluate nil)

(defconst ex-test--ok 0)
(defconst ex-test--fail 0)
(defun ex-test--check (cond name)
  (if cond
      (progn (cl-incf ex-test--ok) (message "ok    %s" name))
    (cl-incf ex-test--fail)
    (message "FAIL  %s" name)))

(defconst ex-test--total 58)

(defun ex-test--wait-live (&optional timeout)
  "Wait until the live server answered every pending request."
  (let ((deadline (+ (float-time) (or timeout 60))))
    (while (and (< (float-time) deadline)
                (or (not (process-live-p ob-pele-live--process))
                    (> (hash-table-count ob-pele-live--pending) 0)))
      (when (process-live-p ob-pele-live--process)
        (accept-process-output ob-pele-live--process 0.1)))))

(defun ex-test--stats ()
  "Count image and error overlays in the current buffer."
  (let ((imgs 0) (errs 0))
    (dolist (ov (ob-pele-live--overlays))
      (let ((bs (overlay-get ov 'before-string)))
        (cond ((and (stringp bs) (get-text-property 0 'display bs))
               (cl-incf imgs))
              ((and (stringp bs) (get-text-property 0 'face bs))
               (cl-incf errs)))))
    (cons imgs errs)))

(defun ex-test--count-matches (file regexp)
  (with-temp-buffer
    (insert-file-contents file)
    (goto-char (point-min))
    (count-matches regexp)))

(let ((org-file (expand-file-name "test/pele-examples.org" ob-pele--repo))
      (html-file (expand-file-name "test/pele-examples.html" ob-pele--repo))
      (tex-file (expand-file-name "test/pele-examples.tex" ob-pele--repo))
      (assets-dir (expand-file-name "test/assets" ob-pele--repo)))

  ;; Clean artifacts from previous runs.
  (when (file-exists-p html-file) (delete-file html-file))
  (when (file-exists-p tex-file) (delete-file tex-file))
  (when (file-exists-p assets-dir)
    (delete-directory assets-dir :recursive))

  (find-file org-file)

  ;; ------------------------------------------------ 1. live preview --------
  (ob-pele-live-mode 1)
  (ex-test--wait-live)
  (let ((stats (ex-test--stats)))
    (message "-- live: %s images, %s errors --" (car stats) (cdr stats))
    (ex-test--check (= (car stats) ex-test--total)
                    (format "live preview: all %d diagrams painted as images"
                            ex-test--total))
    (ex-test--check (= (cdr stats) 0)
                    "live preview: zero render errors"))
  (ob-pele-live-mode -1)

  ;; ------------------------------------------------ 2. HTML export ---------
  (org-html-export-to-html)
  (ex-test--check (file-exists-p html-file) "HTML export: file produced")
  ;; Count ROOT pele SVGs: pele embeds icons as nested <svg> elements,
  ;; so counting every "<svg" would over-count.
  (ex-test--check (equal (ex-test--count-matches html-file "class=\"pele pele-")
                         ex-test--total)
                  (format "HTML export: %d raw SVGs embedded inline"
                          ex-test--total))
  (ex-test--check (equal (ex-test--count-matches html-file "<img") 0)
                  "HTML export: zero <img> tags")

  ;; ------------------------------------------------ 3. LaTeX export --------
  (org-latex-export-to-latex)
  (ex-test--check (file-exists-p tex-file) "LaTeX export: .tex produced")
  (ex-test--check (equal (ex-test--count-matches tex-file "\\\\includegraphics")
                         ex-test--total)
                  (format "LaTeX export: %d includegraphics"
                          ex-test--total))
  (let ((pdfs (and (file-exists-p assets-dir)
                   (length (directory-files assets-dir
                                            :full "[^\\.]+\\.pdf\\'")))))
    (ex-test--check (equal pdfs ex-test--total)
                    (format "LaTeX export: %d vector PDFs in assets/"
                            ex-test--total))
    ;; Every referenced PDF must exist.
    (let ((missing 0))
      (with-temp-buffer
        (insert-file-contents tex-file)
        (goto-char (point-min))
        (while (re-search-forward "\\\\includegraphics\\(?:\\[[^]]*\\]\\)?{\\([^}]+\\)}" nil t)
          (unless (file-exists-p (match-string 1)) (cl-incf missing))))
      (ex-test--check (zerop missing)
                      "LaTeX export: every includegraphics resolves to a file")))

  ;; The .org source must remain untouched.
  (ex-test--check (and (not (string-match-p "#\\+RESULTS" (buffer-string)))
                       (not (string-match-p "begin_export" (buffer-string))))
                  "org source: no export residue in the .org file"))

(if (zerop ex-test--fail)
    (progn (message "\nALL OK (%d checks)" ex-test--ok)
           (kill-emacs 0))
  (message "\n%d checks FAILED" ex-test--fail)
  (kill-emacs 1))
