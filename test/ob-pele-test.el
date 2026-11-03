;;; test/ob-pele-test.el --- batch verification for ob-pele.el -*- lexical-binding: t; -*-

;; Run from anywhere (it derives its own path):
;;   emacs --batch -L . -l test/ob-pele-test.el
;; Requires: Emacs with SVG support, Node >= 20 on PATH, `npm install' done.

(require 'cl-lib)
(require 'subr-x)

(defvar ob-pele--repo
  (file-name-directory
   (directory-file-name (file-name-directory load-file-name))))

(add-to-list 'load-path ob-pele--repo)
(setq ob-pele-script (expand-file-name "bin/pele-render.mjs" ob-pele--repo))

(require 'ob-pele)
(require 'org)

(setq org-confirm-babel-evaluate nil)

(defconst ob-pele-test--ok 0)
(defconst ob-pele-test--fail 0)
(defun ob-pele-test--check (cond name)
  (if cond
      (progn (cl-incf ob-pele-test--ok) (message "ok    %s" name))
    (cl-incf ob-pele-test--fail)
    (message "FAIL  %s" name)))

(defun ob-pele-test--wait-live (&optional timeout)
  "Wait until the server has answered every pending request."
  (let ((deadline (+ (float-time) (or timeout 5))))
    (while (and (< (float-time) deadline)
                (or (not (process-live-p ob-pele-live--process))
                    (> (hash-table-count ob-pele-live--pending) 0)))
      (when (process-live-p ob-pele-live--process)
        (accept-process-output ob-pele-live--process 0.1)))))

(defun ob-pele-test--stats ()
  "Count image overlays and error overlays in the current buffer."
  (let ((imgs 0) (errs 0))
    (dolist (ov (ob-pele-live--overlays))
      (let ((bs (overlay-get ov 'before-string)))
        (cond ((and (stringp bs) (get-text-property 0 'display bs))
               (cl-incf imgs))
              ((and (stringp bs) (get-text-property 0 'face bs))
               (cl-incf errs)))))
    (cons imgs errs)))

;; ---------------------------------------------------------------------------
;; Part 1: org-babel execution (C-c C-c) over the demo file
;; ---------------------------------------------------------------------------
(let ((demo (expand-file-name "test/org-demo.org" ob-pele--repo)))
  (find-file demo)
  (org-babel-execute-buffer)
  (message "-- demo executed --")
  (ob-pele-test--check
   (file-exists-p "/tmp/ob-pele-demo-flowchart.svg")
   "C-c C-c: flowchart written to :file")
  (ob-pele-test--check
   (file-exists-p "/tmp/ob-pele-demo-chart.svg")
   "C-c C-c: xychart written to :file")
  (ob-pele-test--check
   (file-exists-p (expand-file-name "ob-pele-preview.svg" temporary-file-directory))
   "C-c C-c without :file: quick-preview SVG generated"))

;; ---------------------------------------------------------------------------
;; Part 2: live preview (overlays) in a scratch buffer
;; ---------------------------------------------------------------------------
(let ((buf (get-buffer-create "*ob-pele-test*")))
  (with-current-buffer buf
    (org-mode)
    (insert "#+begin_src pele\n"
            "flowchart LR\n"
            "  A[One] --> B[Two]\n"
            "#+end_src\n\n"
            "#+begin_src pele\n"
            "xychart-beta\n"
            "  x-axis [A, B]\n"
            "  bar [1, 2]\n"
            "#+end_src\n\n"
            "#+begin_src pele\n"
            "flowchart TD\n"
            "  A -->\n"
            "#+end_src\n")
    (goto-char (point-min))
    (ob-pele-live-mode 1)
    (ob-pele-test--wait-live)
    (let ((stats (ob-pele-test--stats)))
      (message "-- live: %s images, %s errors --" (car stats) (cdr stats))
      (ob-pele-test--check (= (car stats) 2) "live: 2 diagrams painted as images")
      (ob-pele-test--check (= (cdr stats) 1) "live: syntax error painted as warning"))

    ;; Live edit: change Two -> Three and re-render.
    (search-forward "Two")
    (replace-match "Three")
    (goto-char (match-beginning 0))
    (ob-pele-live--update (point))
    (ob-pele-test--wait-live)
    (let ((source (and (ob-pele-live--overlays)
                       (overlay-get (car (ob-pele-live--overlays)) 'ob-pele-source))))
      (ob-pele-test--check (and source (string-match-p "Three" source))
                           "live: edit re-rendered"))

    ;; Sweep: delete the broken block and check its overlay goes away.
    (goto-char (point-min))
    (search-forward "flowchart TD")
    (let ((start (save-excursion (goto-char (match-beginning 0))
                                 (forward-line -1)
                                 (point)))
          (end (save-excursion (goto-char (match-end 0))
                               (re-search-forward "#\\+end_src")
                               (forward-line 1)
                               (point))))
      (delete-region start end))
    (ob-pele-live--sweep)
    (let ((stats (ob-pele-test--stats)))
      (message "-- after sweep: %s images, %s errors --" (car stats) (cdr stats))
      (ob-pele-test--check (= (cdr stats) 0) "sweep: deleted block's overlay removed")
      (ob-pele-test--check (= (car stats) 2) "sweep: other overlays untouched"))

    (ob-pele-live-mode -1)
    (ob-pele-test--check (null (ob-pele-live--overlays))
                         "mode off: overlays cleaned up")))

;; ---------------------------------------------------------------------------
;; Part 3: header args reach the wrapper (CLI pass-through)
;; ---------------------------------------------------------------------------
(let ((svg (make-temp-file "ob-pele-width-" nil ".svg")))
  (org-babel-execute:pele
   "flowchart LR\n  A[Wide] --> B[Diagram]\n"
   `((:file . ,svg) (:width . 300) (:size . 20) (:font . "Georgia")))
  (ob-pele-test--check (and (file-exists-p svg)
                            (with-temp-buffer
                              (insert-file-contents svg)
                              (goto-char (point-min))
                              (and (re-search-forward "font:20px" nil t)
                                   (re-search-forward "font-family:Georgia" nil t))))
                       "headers: :width/:size/:font passed to pele"))

;; ---------------------------------------------------------------------------
;; Part 4: syntax error on execution reports line and column
;; ---------------------------------------------------------------------------
(let ((err (condition-case e
              (progn (org-babel-execute:pele "flowchart TD\n  A -->\n" '())
                     nil)
            (error (cadr e)))))
  (ob-pele-test--check (and err (string-match-p "line 2" err))
                       "C-c C-c: error with line and column"))

;; ---------------------------------------------------------------------------
(if (zerop ob-pele-test--fail)
    (progn (message "\nALL OK (%d checks)" ob-pele-test--ok)
           (kill-emacs 0))
  (message "\n%d checks FAILED" ob-pele-test--fail)
  (kill-emacs 1))
