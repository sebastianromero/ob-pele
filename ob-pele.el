;;; ob-pele.el --- org-babel backend and live preview for pele diagrams -*- lexical-binding: t; -*-

;; Version: 0.4.0
;; Package-Requires: ((emacs "27.1"))
;; Keywords: org, babel, diagrams, mermaid, tools
;; URL: https://github.com/sebastianromero/ob-pele
;; SPDX-License-Identifier: MIT

;;; Commentary:

;; org-babel backend for pele (https://pele.run), the Mermaid-to-SVG
;; renderer, with live preview inside the org buffer.
;;
;; Requirements: Emacs >= 27.1 with SVG image support, Node >= 20, and
;; this repository with its Node dependencies installed (`npm install').
;;
;; Setup (init.el):
;;
;;   (add-to-list 'load-path "~/path/to/ob-pele")
;;   (require 'ob-pele)
;;   (add-hook 'org-mode-hook #'ob-pele-live-mode)
;;
;; Usage: in any .org file, write
;;
;;   #+begin_src pele
;;   flowchart LR
;;     A[Hello] --> B[Emacs]
;;   #+end_src
;;
;; and the diagram appears below the block, updating as you type.
;; The <pe TAB structure template inserts an empty block.
;;
;; C-c C-c with :file chart.svg writes the SVG and links it in
;; #+RESULTS; without :file it shows a quick preview buffer.  Header
;; args: :theme light|dark|auto, :width px, :size px, :font "name".
;;
;; Export: HTML backends embed the raw SVG inline; LaTeX/Beamer
;; converts each diagram to vector PDF and includes it with
;; \includegraphics (LaTeX cannot include SVG).

;;; Code:

(require 'ob)
(require 'json)
(require 'cl-lib)
(require 'subr-x)

(defgroup ob-pele nil
  "Mermaid diagrams rendered with pele in org-babel."
  :group 'org-babel)

(defcustom ob-pele-node "node"
  "Name or path of the Node executable (>= 20)."
  :type '(choice string file))

(defcustom ob-pele-script
  (expand-file-name
   "bin/pele-render.mjs"
   (file-name-directory (or load-file-name buffer-file-name default-directory)))
  "Path of the pele-render.mjs wrapper shipped in this repository."
  :type 'file)

(defcustom ob-pele-theme 'auto
  "Default palette: `light', `dark', or `auto' (follows the frame)."
  :type '(choice (const light) (const dark) (const auto)))

(defcustom ob-pele-inline-images t
  "After C-c C-c with :file, refresh inline images in the buffer."
  :type 'boolean)

(defcustom ob-pele-live-delay 0.4
  "Seconds of idle time before re-rendering in `ob-pele-live-mode'."
  :type 'number)

(defcustom ob-pele-live-max-width nil
  "Maximum on-screen width in pixels of the live preview.
nil means the width of the selected window."
  :type '(choice (const :tag "Window width" nil) integer))

(defcustom ob-pele-latex-image-dir "assets"
  "Directory (next to the .org file) for PDFs on LaTeX/Beamer export.
LaTeX cannot include SVG, so diagrams are converted to vector PDF with
rsvg-convert (inkscape or ImageMagick as fallbacks) and stored here.
Each diagram reuses a deterministic file name derived from its source."
  :type 'string)

;;;###autoload
(defvar org-babel-default-header-args:pele
  '((:results . "file") (:exports . "results"))
  "Default header args for pele blocks.
`:exports results' makes the exported document show the diagram instead
of the source code.  `:results file' makes org insert the [[file:]] link
to the generated SVG as the block result.  Set `:exports both' on a
block to also show its code.")

;;; org integration (block editing and templates)

(with-eval-after-load 'org-src
  ;; C-c ' inside the block: mermaid-mode when available, else fundamental.
  (add-to-list 'org-src-lang-modes
               (cons "pele" (if (fboundp 'mermaid-mode) 'mermaid 'fundamental))))

(with-eval-after-load 'org
  ;; <pe TAB inserts a #+begin_src pele block.
  (add-to-list 'org-structure-template-alist '("pe" . "src pele")))

;;; Utilities

(defun ob-pele--node ()
  "Return the Node executable path, or signal an error."
  (cond ((and (file-name-absolute-p ob-pele-node)
              (file-executable-p ob-pele-node))
         ob-pele-node)
        ((executable-find ob-pele-node))
        (t (error "ob-pele: cannot find Node (>= 20) in `exec-path'"))))

(defun ob-pele--check-setup ()
  "Signal an error when the wrapper script is missing."
  (unless (file-exists-p ob-pele-script)
    (error "ob-pele: cannot find %s (did you run `npm install' in the repo?)"
           ob-pele-script)))

(defun ob-pele--resolve-theme (&optional theme)
  "Resolve THEME (string or symbol) to either `light' or `dark'."
  (let ((theme (or theme ob-pele-theme)))
    (pcase theme
      ((or `light `dark) theme)
      (`auto (if (eq (or (frame-parameter (selected-frame) 'background-mode)
                         frame-background-mode)
                     'dark)
                 'dark 'light))
      ((pred stringp) (if (equal (downcase theme) "dark") 'dark 'light))
      (_ 'light))))

(defun ob-pele--dedent (body)
  "Remove the common indentation of BODY, keeping relative indentation.
Some diagram types (mindmap, timeline) encode structure as indentation,
so only the shared prefix is stripped."
  (with-temp-buffer
    (insert body)
    (let ((min-indent most-positive-fixnum))
      (goto-char (point-min))
      (while (not (eobp))
        (unless (looking-at-p "[ \t]*$")
          (setq min-indent (min min-indent (current-indentation))))
        (forward-line 1))
      (when (= min-indent most-positive-fixnum) (setq min-indent 0))
      (when (> min-indent 0)
        (goto-char (point-min))
        (while (not (eobp))
          (unless (looking-at-p "[ \t]*$")
            (delete-region (point)
                           (+ (point) (min min-indent (current-indentation)))))
          (forward-line 1))))
    (buffer-string)))

(defun ob-pele--run-once (body args)
  "Run pele-render once with ARGS and BODY on stdin; return its output.
Signal an error when the process exits with a non-zero status."
  (ob-pele--check-setup)
  (let ((out-buf (generate-new-buffer " *ob-pele-run*")))
    (unwind-protect
        (with-temp-buffer
          (insert body)
          (let* ((coding-system-for-write 'utf-8)
                 (status (apply #'call-process-region
                                (point-min) (point-max)
                                (ob-pele--node) nil out-buf nil
                                ob-pele-script args))
                 (out (with-current-buffer out-buf (buffer-string))))
            (if (zerop status)
                out
              (error "ob-pele: %s"
                     (if (string-empty-p (string-trim out))
                         (format "pele failed (exit %s)" status)
                       (string-trim (replace-regexp-in-string
                                     "\\\\`pele: " "" (string-trim out))))))))
      (kill-buffer out-buf))))

;;; org-babel backend (C-c C-c)

(defun ob-pele--cli-args (params)
  "Translate header args from PARAMS into pele-render CLI options."
  (let* ((tonum (lambda (v)
                  (cond ((null v) nil)
                        ((stringp v) (string-to-number v))
                        (t v))))
         (width (funcall tonum (cdr (assq :width params))))
         (size (funcall tonum (cdr (assq :size params))))
         (font (cdr (assq :font params)))
         (args (list "--theme" (symbol-name
                                (ob-pele--resolve-theme
                                 (cdr (assq :theme params)))))))
    ;; Optional :width, :size and :font.
    (when (and (numberp width) (> width 0))
      (setq args (append args (list "--width" (number-to-string width)))))
    (when (and (numberp size) (> size 0))
      (setq args (append args (list "--size" (number-to-string size)))))
    (when (and (stringp font) (not (string-empty-p font)))
      (setq args (append args (list "--font" font))))
    args))

(defun ob-pele--render-to-file (source params file)
  "Render SOURCE with PARAMS, writing the SVG to FILE.  Return FILE."
  (ob-pele--run-once source
                     (append (ob-pele--cli-args params)
                             (list "--out" (expand-file-name file))))
  file)

(defun ob-pele--svg->pdf (svg pdf)
  "Convert the SVG file SVG to the vector PDF file PDF.
Uses rsvg-convert (librsvg), falling back to inkscape or ImageMagick."
  (let ((rsvg (executable-find "rsvg-convert"))
        (inkscape (executable-find "inkscape"))
        (magick (or (executable-find "magick") (executable-find "convert"))))
    (cond
     (rsvg
      (unless (zerop (call-process rsvg nil nil nil "-f" "pdf" "-o" pdf svg))
        (error "ob-pele: rsvg-convert failed while converting %s" svg)))
     (inkscape
      (unless (zerop (call-process inkscape nil nil nil "--export-type=pdf"
                                   (concat "--export-filename=" pdf) svg))
        (error "ob-pele: inkscape failed while converting %s" svg)))
     (magick
      (unless (zerop (call-process magick nil nil nil svg pdf))
        (error "ob-pele: %s failed while converting %s" magick svg)))
     (t (error "ob-pele: LaTeX export needs an SVG-to-PDF converter; install rsvg-convert (brew install librsvg / apt install librsvg2-bin)"))))
  (unless (file-exists-p pdf)
    (error "ob-pele: %s was not produced" pdf)))

(defun ob-pele--export-pdf (source params file)
  "LaTeX/Beamer export path (and other non-HTML backends): vector PDF.
LaTeX cannot include SVG with \\includegraphics, so the diagram is
rendered and converted to PDF.  Without :file the PDF is written to
`ob-pele-latex-image-dir'/pele-<hash>.pdf next to the .org file; with
:file x.svg a twin x.pdf is written next to it.  The :file entry of the
export COPY (never of the real .org) is repointed to the PDF so that
org builds the link and LaTeX turns it into \\includegraphics.
Follows the ob-dot pattern: return nil, org derives the link from :file."
  (let* ((dir (if buffer-file-name
                  (file-name-directory buffer-file-name)
                default-directory))
         (pdf (if file
                  (concat (file-name-sans-extension (expand-file-name file dir))
                          ".pdf")
                (expand-file-name
                 (format "pele-%s.pdf"
                         (sha1 (format "%S|%S|%S|%S"
                                       source
                                       (cdr (assq :theme params))
                                       (cdr (assq :width params))
                                       (cdr (assq :size params)))))
                 (expand-file-name ob-pele-latex-image-dir dir)))))
    (make-directory (file-name-directory pdf) t)
    (let ((svg (make-temp-file "ob-pele-" nil ".svg")))
      (ob-pele--render-to-file source params svg)
      (unwind-protect
          (ob-pele--svg->pdf svg pdf)
        (delete-file svg)))
    ;; Export copy only: make the link point to the actual PDF.
    (if file
        (setcdr (assq :file params) pdf)
      (nconc params (list (cons :file pdf))))
    nil))

;;;###autoload
(defun org-babel-execute:pele (body params)
  "Render BODY (Mermaid syntax) with pele.
On export: HTML backends embed the raw SVG inline (via the `:results
html' default set by the export hook); LaTeX/Beamer and every other
backend produce a vector PDF with \\includegraphics (LaTeX cannot
include SVG).  Interactive: with :file, write the SVG and return nil
(org inserts the [[file:]] link); without :file, show a quick preview."
  (ob-pele--check-setup)
  (let* ((exporting (bound-and-true-p org-export-current-backend))
         (source (ob-pele--dedent body))
         (file (cdr (assq :file params))))
    (cond
     ((and exporting
           (org-export-derived-backend-p org-export-current-backend 'html))
      ;; HTML: raw SVG embedded in the page.
      (when file
        (ob-pele--render-to-file source params file))
      (ob-pele--run-once source (ob-pele--cli-args params)))
     (exporting
      ;; LaTeX/Beamer and others: vector PDF + \includegraphics.
      (ob-pele--export-pdf source params file))
     (file
      (ob-pele--render-to-file source params file)
      (when ob-pele-inline-images
        ;; Deferred: org inserts the link only after this function returns.
        (let ((buf (current-buffer)))
          (run-at-time
           0.2 nil
           (lambda ()
             (when (buffer-live-p buf)
               (with-current-buffer buf
                 (when (derived-mode-p 'org-mode)
                   (condition-case nil
                       (org-display-inline-images)
                     (error nil)))))))))
      nil)  ; signal: output has already been written to :file (as ob-dot)
     (t
      (let ((tmp (expand-file-name "ob-pele-preview.svg"
                                   temporary-file-directory)))
        (ob-pele--render-to-file source params tmp)
        (ob-pele--preview tmp)
        nil)))))

(defun ob-pele--preview (svg-file)
  "Show SVG-FILE as a quick preview (C-c C-c without :file)."
  (if (display-graphic-p)
      (let ((buf (get-buffer-create "*ob-pele preview*")))
        (with-current-buffer buf
          (special-mode)
          (let ((inhibit-read-only t))
            (erase-buffer)
            (insert-image (create-image svg-file 'svg t))))
        (display-buffer buf))
    (message "ob-pele: SVG ready at %s" svg-file)))

;;; Export: raw SVG directly into the HTML

(defun ob-pele--export-prepare (backend)
  "Prepare the export copy according to BACKEND.
HTML backends only: the language default becomes `:results html'
(buffer-local in the copy) and explicit `:results file' headers are
rewritten, so org embeds the raw SVG in the exported HTML.
Nothing is needed here for LaTeX/Beamer: `org-babel-execute:pele'
produces the PDF and the \\includegraphics link on its own.
`org-export-before-processing-functions' runs on a temporary COPY of
the buffer, never on the real .org file."
  (when (org-export-derived-backend-p backend 'html)
    (setq-local org-babel-default-header-args:pele
                '((:results . "html") (:exports . "results")))
    (save-excursion
      (goto-char (point-min))
      (while (re-search-forward
              "^[ \\t]*#\\+begin_src[ \\t]+pele\\([^\\n\\r]*\\)" nil t)
        (let ((headers (match-string 1)))
          ;; :results file ... -> :results html (in the copy only).
          (when (string-match ":results[ \\t]+file\\([ \\t]+replace\\)?" headers)
            (setq headers (replace-match " :results html" t t headers))
            (replace-match headers t t nil 1)))))))

(with-eval-after-load 'ox
  (add-hook 'org-export-before-processing-functions
            #'ob-pele--export-prepare))

;;; Live preview in the buffer

(defvar ob-pele-live--process nil)
(defvar ob-pele-live--pending nil)         ; request id -> overlay
(defvar ob-pele-live--buf "")
(defvar ob-pele-live--id 0)
(defvar ob-pele-live--timer nil)
(defvar-local ob-pele-live--tick nil)

;; Diagram type keywords (avoids sending garbage to the server while
;; the first line of the block is still being typed).
(defvar ob-pele-live--type-re
  (concat
   "^[ \\t]*\\(?:"
   (mapconcat
    #'identity
    '("flowchart" "graph" "sequencediagram" "classdiagram" "statediagram"
      "erdiagram" "journey" "gantt" "pie" "quadrantchart"
      "requirementdiagram" "gitgraph" "mindmap" "timeline" "sankey"
      "xychart" "block" "packet" "kanban" "radar" "treemap" "venn"
      "wardley" "usecase" "cynefin" "ishikawa" "treeview" "swimlane"
      "agentflow" "railroad" "eventmodeling" "architecture"
      "c4context" "c4component" "c4dynamic" "c4deployment" "c4sequence")
    "\\|")
   "\\)[ \t\r\n-]")
  "Regexp matching the first line of a valid pele/Mermaid diagram.")

(defun ob-pele-live--typed-p (source)
  "Return non-nil when SOURCE seems to start with a known diagram type."
  (and (not (string-blank-p source))
       (string-match-p ob-pele-live--type-re (downcase source))))

(defun ob-pele-live--ensure-server ()
  "Start the persistent pele-render server when it is not running."
  (unless (fboundp 'json-parse-string)
    (error "ob-pele: this Emacs lacks native JSON support (built without libjansson)"))
  (unless (process-live-p ob-pele-live--process)
    (ob-pele--check-setup)
    (setq ob-pele-live--buf ""
          ob-pele-live--process
          (make-process
           :name "ob-pele"
           :command (list (ob-pele--node) ob-pele-script "serve")
           :connection-type 'pipe
           :coding 'utf-8
           :noquery t
           :filter #'ob-pele-live--filter
           :sentinel #'ob-pele-live--sentinel))))

(defun ob-pele-live--sentinel (_process event)
  "Report server termination and forget the dead process."
  (when (and ob-pele-live--process
             (memq (process-status ob-pele-live--process) '(exit signal)))
    (setq ob-pele-live--process nil)
    (message "ob-pele: server terminated (%s)" (string-trim event))))

(defun ob-pele-live--filter (_proc string)
  "Accumulate server output and dispatch each complete JSON line."
  (setq ob-pele-live--buf (concat ob-pele-live--buf string))
  (let ((i (string-match-p "\n" ob-pele-live--buf)))
    (while i
      (let ((line (substring ob-pele-live--buf 0 i)))
        (setq ob-pele-live--buf (substring ob-pele-live--buf (1+ i)))
        (when (and (not (equal line "")) (string-prefix-p "{" line))
          (condition-case nil
              (ob-pele-live--handle line)
            (error nil)))
        (setq i (string-match-p "\n" ob-pele-live--buf))))))

(defun ob-pele-live--handle (line)
  "Process one JSON response LINE and paint its overlay."
  (let* ((resp (json-parse-string line
                                  :object-type 'alist
                                  :false-object nil
                                  :null-object nil))
         (id (cdr (assq 'id resp)))
         (ov (and id (gethash id ob-pele-live--pending))))
    (when ov
      (remhash id ob-pele-live--pending)
      (when (overlay-buffer ov)
        (with-current-buffer (overlay-buffer ov)
          (ob-pele-live--paint ov resp))))))

(defun ob-pele-live--make-image (svg width)
  "Build an image object for SVG, capped at the available width."
  (let* ((maxw (or ob-pele-live-max-width
                   (and (display-graphic-p) (window-body-width nil t))))
         (props (and maxw width (> width (* 1.25 maxw))
                     (list :width (floor maxw)))))
    (apply #'create-image svg 'svg t (append props '(:ascent center)))))

(defun ob-pele-live--paint (ov resp)
  "Paint the response RESP (image or error) onto the overlay OV."
  (if (cdr (assq 'ok resp))
      (let* ((svg (cdr (assq 'svg resp)))
             (width (cdr (assq 'width resp)))
             (img (ob-pele-live--make-image svg width)))
        (overlay-put ov 'before-string
                     (concat (propertize " " 'display img) "\n")))
    (let* ((err (cdr (assq 'error resp)))
           (msg (cdr (assq 'message err)))
           (line (cdr (assq 'line err)))
           (col (cdr (assq 'column err))))
      (overlay-put ov 'before-string
                   (propertize
                    (format "pele: %s%s\n"
                            (or msg "error")
                            (if (and (numberp line) (> line 0))
                                (format " (line %d, column %d)" line col)
                              ""))
                    'face 'warning)))))

(defun ob-pele-live--block-at (pos)
  "Return the pele src-block element at POS, or nil."
  (save-excursion
    (goto-char pos)
    (let ((el (org-element-context)))
      ;; Walk up the parents until the block (point on #+begin_src, etc.).
      (while (and el (not (eq (org-element-type el) 'src-block)))
        (setq el (org-element-property :parent el)))
      (and (eq (org-element-type el) 'src-block)
           (equal (downcase (or (org-element-property :language el) "")) "pele")
           el))))

(defun ob-pele-live--insert-pos (el)
  "Return the bol position of the line after the #+end_src of block EL."
  (save-excursion
    (goto-char (org-element-property :begin el))
    (if (re-search-forward "^[ \\t]*#\\+end_src" (org-element-property :end el) t)
        (progn (forward-line 1) (point))
      (org-element-property :end el))))

(defun ob-pele-live--overlays ()
  "Return the ob-pele overlays of the current buffer."
  (cl-remove-if-not (lambda (ov) (overlay-get ov 'ob-pele))
                    (overlays-in (point-min) (point-max))))

(defun ob-pele-live--overlay-for (el)
  "Return the overlay right after block EL, creating it when needed."
  (let ((at (ob-pele-live--insert-pos el)))
    ;; overlays-in (not overlays-at) to include zero-width overlays.
    (or (cl-find-if (lambda (ov) (overlay-get ov 'ob-pele)) (overlays-in at at))
        (let ((ov (make-overlay at at)))
          (overlay-put ov 'ob-pele t)
          ov))))

(defun ob-pele-live--update (&optional pos)
  "Send the pele block at POS (or point) for rendering when its source changed."
  (when (derived-mode-p 'org-mode)
    (let ((el (ob-pele-live--block-at (or pos (point)))))
      (when el
        (ob-pele-live--ensure-server)
        (let* ((source (ob-pele--dedent (org-element-property :value el)))
               (ov (ob-pele-live--overlay-for el)))
          (when (and (ob-pele-live--typed-p source)
                     (not (equal source (overlay-get ov 'ob-pele-source))))
            (overlay-put ov 'ob-pele-source source)
            (let ((id (cl-incf ob-pele-live--id)))
              (puthash id ov ob-pele-live--pending)
              (condition-case nil
                  (process-send-string
                   ob-pele-live--process
                   (concat (json-encode
                            `((id . ,id)
                              (source . ,source)
                              (options . ((theme . ,(ob-pele--resolve-theme))))))
                           "\n"))
                (error (remhash id ob-pele-live--pending))))))))))

(defun ob-pele-live--sweep ()
  "Synchronize overlays with the pele blocks of the buffer.
Remove orphans and duplicates: exactly one overlay per block, placed at
the correct position."
  (let ((valid (make-hash-table :test 'eql))
        (seen (make-hash-table :test 'eql)))
    (org-element-map (org-element-parse-buffer) 'src-block
      (lambda (el)
        (when (equal (downcase (or (org-element-property :language el) "")) "pele")
          (puthash (ob-pele-live--insert-pos el) t valid))))
    (dolist (ov (ob-pele-live--overlays))
      (let ((p (overlay-start ov)))
        (if (and (gethash p valid) (not (gethash p seen)))
            (puthash p t seen)
          (delete-overlay ov))))))

(defun ob-pele-live--post-command ()
  "Re-schedule the debounced render after each command."
  (when ob-pele-live-mode
    (when ob-pele-live--timer (cancel-timer ob-pele-live--timer))
    (let ((buf (current-buffer)) (pos (point)))
      (setq ob-pele-live--timer
            (run-with-idle-timer
             ob-pele-live-delay nil
             (lambda ()
               (when (buffer-live-p buf)
                 (with-current-buffer buf
                   (when ob-pele-live-mode
                     (let ((tick (buffer-chars-modified-tick)))
                       (unless (equal tick ob-pele-live--tick)
                         (setq ob-pele-live--tick tick)
                         (ob-pele-live--sweep)))
                     (ob-pele-live--update pos))))))))))

(defun ob-pele-live--render-all ()
  "Sweep orphan overlays and render every pele block in the buffer."
  (ob-pele-live--sweep)
  (save-excursion
    (goto-char (point-min))
    (let ((case-fold-search t))
      (while (re-search-forward "^[ \\t]*#\\+begin_src[ \\t]+pele\\>" nil t)
        (ob-pele-live--update (line-beginning-position))))))

;;;###autoload
(define-minor-mode ob-pele-live-mode
  "Live preview of pele blocks: SVG below each block while you type."
  :lighter " pele-live"
  (if ob-pele-live-mode
      (progn
        (unless ob-pele-live--pending
          (setq ob-pele-live--pending (make-hash-table :test 'eql)))
        (add-hook 'post-command-hook #'ob-pele-live--post-command nil t)
        (ob-pele-live--render-all))
    (remove-hook 'post-command-hook #'ob-pele-live--post-command t)
    (when ob-pele-live--timer (cancel-timer ob-pele-live--timer))
    (dolist (ov (ob-pele-live--overlays))
      (delete-overlay ov))))

(provide 'ob-pele)
;;; ob-pele.el ends here
