;;; ntrm-mode.el --- Show images with ntrm, also in a terminal  -*- lexical-binding: t; -*-

;; Author: Naheel Azawy
;; Maintainer: Naheel Azawy
;; Version: 0.1
;; Package-Requires: ((emacs "27.1"))

;;; Commentary:

;; With `ntrm-mode' on, an image file opens in `ntrm-image-mode' and ntrm
;; draws it: in a terminal frame over the Emacs window (Emacs must run in an
;; ntrm terminal, directly or through tmux; elsewhere nothing is drawn), in a
;; graphical frame in a window of ntrm.
;;
;;   (require 'ntrm-mode)
;;   (ntrm-mode 1)
;;
;; In Org, Markdown, HTML, reStructuredText, LaTeX and AsciiDoc buffers on a
;; terminal, `ntrm-inline-mode' (turned on by `ntrm-mode') leaves room under a
;; line that links to a local image and draws it there.  C-c C-x C-v hides and
;; shows the pictures.  Remote images are not fetched.  Graphical frames keep
;; what the major mode does itself.
;;
;; In an image buffer: n and p go to the next and previous image of the
;; directory, o opens it in an ntrm window, g draws it again, C-c C-c shows the
;; file as text, q leaves.

;;; Code:

(require 'seq)
(require 'subr-x)
(require 'url-util)

(defvar ntrm-mode)
(defvar ntrm-inline-mode)
(declare-function org-attach-dir "org-attach")
(declare-function org-in-block-p "org")
(declare-function markdown-code-block-at-pos "ext:markdown-mode")

(defgroup ntrm nil
  "Images shown by ntrm."
  :group 'image)

(defcustom ntrm-program "ntrm"
  "The ntrm program."
  :type 'string)

(defcustom ntrm-extensions '("png" "jpg" "jpeg" "gif" "webp" "bmp" "svg")
  "File name extensions opened in `ntrm-image-mode'."
  :type '(repeat string))

(defcustom ntrm-graphical t
  "Whether graphical frames use an ntrm window too.
When nil, image files opened from a graphical frame use `image-mode'."
  :type 'boolean)

(defcustom ntrm-inline-rows 12
  "Lines a picture under a link takes."
  :type 'integer)

(defcustom ntrm-inline-columns 48
  "Columns a picture under a link may take; it is centred in them."
  :type 'integer)

(defcustom ntrm-inline-automatically t
  "Whether `ntrm-mode' turns on `ntrm-inline-mode' where links are known."
  :type 'boolean)

(defcustom ntrm-link-alist
  (let ((img "<img\\b[^>\n]*?\\bsrc=[\"']\\([^\"'\n]+\\)[\"']"))
    `(((org-mode) "\\[\\[\\([^]\n]+\\)\\]\\]")
      ((markdown-mode markdown-ts-mode)
       "!\\[[^]\n]*\\](\\(<[^>\n]+>\\|[^) \t\n]+\\)\\(?:[ \t]+\"[^\"\n]*\"\\)?)"
       "!\\[[^]\n]*\\]\\(\\[[^]\n]+\\]\\)"
       ,img)
      ((html-mode mhtml-mode web-mode) ,img)
      ((rst-mode)
       "^[ \t]*\\.\\. \\(?:|[^|\n]+| \\)?\\(?:image\\|figure\\)::[ \t]+\\(.*[^ \t\n]\\)")
      ((latex-mode LaTeX-mode)
       "\\\\includegraphics\\*?\\(?:\\[[^]\n]*\\]\\)?{\\([^}\n]+\\)}")
      ((adoc-mode) "image::?\\([^][ \t\n]+\\)\\[")))
  "Where image links are: each entry is (MODES REGEXP...).
The first group of a REGEXP is the file.  A group in brackets is a
Markdown reference."
  :type '(repeat sexp))

(defvar ntrm--overlays nil
  "The overlays that hold room for pictures, one per window and link.")
(defvar ntrm--processes nil
  "Alist of (KEY . PROCESS) for the pictures now on screen.
KEY is a window for an image buffer, an overlay for a link.")
(defvar ntrm--timer nil "Pending call of `ntrm--sync'.")
(defvar ntrm--failures 0 "How many times in a row ntrm ended by itself at once.")

(defun ntrm--regexp ()
  (concat "\\." (regexp-opt ntrm-extensions) "\\'"))

;;; Where to draw

(defun ntrm--environment (frame)
  "The environment for ntrm on behalf of FRAME."
  ;; a client frame has its own: tmux is found through it
  (append (delq nil (mapcar (lambda (name)
                              (let ((value (getenv name frame)))
                                (and value (concat name "=" value))))
                            '("TMUX" "TMUX_PANE")))
          process-environment))

(defun ntrm--inside-p (frame)
  "Whether the terminal of FRAME is one ntrm can draw in.
Asked once per terminal; `ntrm-refresh' asks again."
  (let ((known (terminal-parameter (frame-terminal frame) 'ntrm-inside)))
    (unless known
      (let ((process-environment (ntrm--environment frame))
            (tty (ntrm--tty frame))
            ;; the buffer's own may be remote, or gone
            (default-directory temporary-file-directory))
        (setq known (if (and tty
                             (eql 0 (ignore-errors
                                      (call-process ntrm-program nil nil nil
                                                    "--inside"
                                                    (concat "--tty=" tty)))))
                        'yes
                      'no)))
      (set-terminal-parameter (frame-terminal frame) 'ntrm-inside known))
    (eq known 'yes)))

(defun ntrm--tty (frame)
  "The terminal device of FRAME."
  (let ((name (terminal-name (frame-terminal frame))))
    (if (equal name "/dev/tty")
        ;; the frame Emacs started with: ask what its input really is
        (file-symlink-p (format "/proc/%d/fd/0" (emacs-pid)))
      name)))

(defun ntrm--visible-p (frame)
  (if (display-graphic-p frame)
      (frame-visible-p frame)
    ;; of the frames of one terminal only the top one is on screen
    (eq (tty-top-frame (frame-terminal frame)) frame)))

(defun ntrm--wanted (window)
  "What should be on screen for WINDOW, or nil."
  (let ((frame (window-frame window))
        (buffer (window-buffer window)))
    (when (and (eq (buffer-local-value 'major-mode buffer) 'ntrm-image-mode)
               (ntrm--visible-p frame))
      (let ((file (buffer-file-name buffer)))
        (when (and file (not (file-remote-p file)) (file-readable-p file))
          (let ((stamp (file-attribute-modification-time (file-attributes file))))
            (if (display-graphic-p frame)
                (list 'window file stamp)
              (when (ntrm--inside-p frame)
               (let* ((e (window-body-edges window))
                     (w (- (nth 2 e) (nth 0 e)))
                     ;; the first line holds the caption
                     (h (- (nth 3 e) (nth 1 e) 1)))
                (when (and (> w 7) (> h 0))
                  (list 'tty file stamp (ntrm--tty frame)
                        (nth 0 e) (1+ (nth 1 e)) w h 0 h)))))))))))

;;; Links

(defun ntrm--patterns ()
  (cdr (seq-find (lambda (entry) (apply #'derived-mode-p (car entry)))
                 ntrm-link-alist)))

(defun ntrm--file (link)
  "The local image that LINK names, or nil."
  (when (string-match "\\`\\[\\(.*\\)\\]\\'" link)
    (let ((name (match-string 1 link)))
      (setq link (save-excursion
                   (goto-char (point-min))
                   (if (re-search-forward
                        (concat "^[ \t]*\\[" (regexp-quote name)
                                "\\]:[ \t]*\\([^ \t\n]+\\)")
                        nil t)
                       (match-string-no-properties 1)
                     "")))))
  (setq link (string-trim link "<" ">"))
  (cond
   ((string-prefix-p "attachment:" link)
    (setq link (and (fboundp 'org-attach-dir)
                    (let ((dir (org-attach-dir)))
                      (and dir (expand-file-name (substring link 11) dir))))))
   (t
    (setq link (string-remove-prefix "file:" link))
    ;; a URL or another kind of link: nothing is fetched
    (when (string-match-p "\\`[[:alpha:]][[:alnum:]+.-]+:" link)
      (setq link nil))))
  ;; expanding a remote name may already connect to its host: a document must
  ;; not be able to cause that
  (when (and link (not (equal link "")) (not (file-remote-p default-directory))
             (not (file-remote-p link))
             (not (file-remote-p (url-unhex-string link))))
    (let* ((plain (expand-file-name link))
           (names (list plain (expand-file-name (url-unhex-string link)))))
      ;; LaTeX lets the extension out
      (unless (file-name-extension plain)
        (setq names (mapcar (lambda (x) (concat plain "." x)) ntrm-extensions)))
      (seq-find (lambda (name)
                  (and (not (file-remote-p name))
                       (string-match-p (ntrm--regexp) (downcase name))
                       (file-regular-p name)
                       (file-readable-p name)))
                names))))

(defun ntrm--in-code-p ()
  (cond ((derived-mode-p 'org-mode)
         (and (fboundp 'org-in-block-p)
              (org-in-block-p '("src" "example" "export" "comment"))))
        ((fboundp 'markdown-code-block-at-pos)
         (and (derived-mode-p 'markdown-mode)
              (markdown-code-block-at-pos (point))))))

(defun ntrm--links (window)
  "List of (END-OF-LINE . FILE) for the links WINDOW can show."
  (with-current-buffer (window-buffer window)
    (let ((patterns (ntrm--patterns))
          (case-fold-search t)
          links)
      (save-excursion
        (save-match-data
          (goto-char (window-start window))
          (forward-line 0)
          (let ((lines (window-body-height window)))
            (while (and (> lines 0) (not (eobp)))
              (let ((eol (line-end-position))
                    file)
                ;; folded away: no picture and no line used.  (A link alone on
                ;; its line may start hidden, as Org hides its brackets.)
                (unless (and (invisible-p (point)) (invisible-p eol))
                  (setq lines (1- lines))
                  (dolist (re patterns)
                    (save-excursion
                      (while (and (not file) (re-search-forward re eol t))
                        (let ((link (match-string-no-properties 1)))
                          (unless (or (invisible-p (match-beginning 1))
                                      (save-excursion (ntrm--in-code-p)))
                            (setq file (save-match-data
                                         (ntrm--file link)))))))))
                (when file (push (cons eol file) links)))
              (forward-line 1)))))
      (nreverse links))))

(defun ntrm--room (window eol file)
  "The overlay that leaves room under the line ending at EOL in WINDOW."
  (with-current-buffer (window-buffer window)
    (let* ((end (min (1+ eol) (1+ (buffer-size))))
           (rows (max 1 (min ntrm-inline-rows (- (window-body-height window) 2))))
           (o (seq-find (lambda (o)
                          (and (eq (overlay-get o 'window) window)
                               (eq (overlay-buffer o) (current-buffer))
                               (= (overlay-start o) eol)
                               (= (overlay-end o) end)))
                        ntrm--overlays)))
      (unless o
        (setq o (make-overlay eol end))
        (overlay-put o 'window window)
        (overlay-put o 'ntrm-inline t)
        (push o ntrm--overlays))
      (unless (equal (overlay-get o 'ntrm-rows) rows)
        (let ((room (make-string rows ?\n)))
          ;; after the last line: keep the cursor before the room
          (when (= eol end) (put-text-property 0 1 'cursor t room))
          (overlay-put o 'after-string room)
          (overlay-put o 'ntrm-rows rows)))
      (overlay-put o 'ntrm-file file)
      o)))

(defun ntrm--reserve ()
  "Make room under the links on screen; drop the room no longer needed."
  (let (used)
    (when (bound-and-true-p ntrm-mode)
      (dolist (frame (frame-list))
        (when (and (not (display-graphic-p frame)) (ntrm--visible-p frame)
                   (ntrm--inside-p frame))
          (dolist (window (window-list frame 'no-minibuffer))
            (let ((buffer (window-buffer window)))
              (when (and (buffer-local-value 'ntrm-inline-mode buffer)
                         (not (buffer-local-value 'ntrm--hidden buffer)))
                (dolist (link (ntrm--links window))
                  (push (ntrm--room window (car link) (cdr link)) used))))))))
    (dolist (o ntrm--overlays)
      (unless (memq o used) (delete-overlay o)))
    (setq ntrm--overlays used)))

(defun ntrm--wanted-link (o)
  "What should be on screen in the room of overlay O, or nil."
  (let* ((window (overlay-get o 'window))
         (file (overlay-get o 'ntrm-file))
         (at (posn-at-point (overlay-start o) window)))
    (when at
      (let* ((frame (window-frame window))
             (edges (window-body-edges window))
             (number (with-selected-window window
                       (if (bound-and-true-p display-line-numbers)
                           (+ 2 (line-number-display-width))
                         0)))
             (row (1+ (cdr (posn-actual-col-row at))))
             (total (overlay-get o 'ntrm-rows))
             (h (min total (- (window-body-height window) row)))
             (w (min ntrm-inline-columns
                     (- (nth 2 edges) (nth 0 edges) number))))
        (when (and (> h 0) (> w 7))
          (list 'tty file
                (file-attribute-modification-time (file-attributes file))
                (ntrm--tty frame)
                (+ (nth 0 edges) number) (+ (nth 1 edges) row)
                w h 0 total))))))

;;; Running ntrm

(defun ntrm--command (want)
  (pcase want
    (`(window ,file ,_)
     (list ntrm-program "show" "--window" file))
    (`(tty ,file ,_ ,tty ,col ,row ,w ,h ,above ,total)
     (list ntrm-program "show" "--hold" (concat "--tty=" tty)
           (format "--pos=%d,%d" col row) (format "--size=%dx%d" w h)
           (format "--clip=%d,%d" above total)
           file))))

(defun ntrm--move (entry want)
  "Put the picture of ENTRY where WANT says, if it is the same picture."
  (let ((old (process-get (cdr entry) 'ntrm-want)))
    (when (and (eq (car want) 'tty) (process-live-p (cdr entry))
               (equal (seq-take old 4) (seq-take want 4)))
      (pcase-let ((`(,col ,row ,w ,h ,above ,total) (nthcdr 4 want)))
        (process-send-string
         (cdr entry)
         (format ":: window size=%dx%d pos=%d,%d clip=%d,%d\n"
                 w h col row above total)))
      (process-put (cdr entry) 'ntrm-want want)
      t)))

(defun ntrm--start (key want)
  (let* ((frame (window-frame (if (overlayp key)
                                  (overlay-get key 'window)
                                key)))
         (process-environment (ntrm--environment frame))
         (default-directory temporary-file-directory)
         (log (get-buffer-create " *ntrm*"))
         (process
          (make-process :name "ntrm" :buffer log :noquery t
                        ;; a pipe: ntrm must not get a terminal of its own
                        :connection-type 'pipe
                        :command (ntrm--command want)
                        :sentinel #'ntrm--sentinel)))
    (process-put process 'ntrm-want want)
    (process-put process 'ntrm-started (float-time))
    (push (cons key process) ntrm--processes)))

(defun ntrm--stop (entry)
  (setq ntrm--processes (delq entry ntrm--processes))
  (let ((process (cdr entry)))
    (process-put process 'ntrm-stopped t)
    ;; TERM lets ntrm take its picture off the screen
    (when (process-live-p process)
      (signal-process process 'TERM))))

(defun ntrm--sentinel (process _event)
  (unless (or (process-live-p process) (process-get process 'ntrm-stopped))
    (let ((entry (rassq process ntrm--processes))
          (want (process-get process 'ntrm-want)))
      (cond
       ((not entry))
       ;; a window was closed by the user: leave it closed
       ((eq (car want) 'window))
       (t
        ;; the terminal dropped it, as it does when Emacs clears the screen
        (setq ntrm--processes (delq entry ntrm--processes))
        (setq ntrm--failures
              (if (< (- (float-time) (process-get process 'ntrm-started)) 1)
                  (1+ ntrm--failures)
                0))
        (if (< ntrm--failures 3)
            (ntrm--schedule)
          (message "ntrm: %s"
                   (with-current-buffer (process-buffer process)
                     (goto-char (point-max))
                     (if (re-search-backward "^ntrm: \\(.*\\)" nil t)
                         (match-string 1)
                       "cannot show the image here")))))))))

(defun ntrm--sync ()
  "Make the pictures on screen match the windows."
  (setq ntrm--timer nil)
  (ntrm--reserve)
  ;; draw the text first: positions are known then, and ntrm does not write
  ;; to the terminal while Emacs does
  (when (or ntrm--overlays ntrm--processes
            (seq-some (lambda (w)
                        (eq (buffer-local-value 'major-mode (window-buffer w))
                            'ntrm-image-mode))
                      (window-list)))
    (redisplay))
  (let (wanted)
    (when (bound-and-true-p ntrm-mode)
      (dolist (frame (frame-list))
        (dolist (window (window-list frame 'no-minibuffer))
          (let ((want (ntrm--wanted window)))
            (when want (push (cons window want) wanted)))))
      (dolist (o ntrm--overlays)
        (let ((want (ntrm--wanted-link o)))
          (when want (push (cons o want) wanted)))))
    (dolist (entry (copy-sequence ntrm--processes))
      (let ((want (cdr (assq (car entry) wanted))))
        (unless (or (equal want (process-get (cdr entry) 'ntrm-want))
                    (and want (ntrm--move entry want)))
          (ntrm--stop entry))))
    (dolist (w wanted)
      (unless (assq (car w) ntrm--processes)
        (condition-case err
            (ntrm--start (car w) (cdr w))
          (error (message "ntrm: %s" (error-message-string err))))))))

(defun ntrm--schedule (&rest _)
  (unless ntrm--timer
    (setq ntrm--timer (run-at-time 0.05 nil #'ntrm--sync))))

(defun ntrm--changed (&rest _)
  "Something the user did may have moved a picture."
  (setq ntrm--failures 0)
  (ntrm--schedule))

(defun ntrm-stop-all ()
  "Take every picture off the screen."
  (mapc #'ntrm--stop (copy-sequence ntrm--processes)))

;;; The buffer

(defun ntrm-refresh ()
  "Draw the pictures again."
  (interactive)
  (ntrm-stop-all)
  (dolist (terminal (terminal-list))
    (set-terminal-parameter terminal 'ntrm-inside nil))
  (redraw-display)
  (ntrm--changed))

(defun ntrm-open-window ()
  "Open this image in an ntrm window."
  (interactive)
  (unless buffer-file-name (user-error "No file"))
  (call-process ntrm-program nil 0 nil "show" "--window" buffer-file-name))

(defun ntrm--step (n)
  (let* ((case-fold-search t)
         (files (directory-files (file-name-directory buffer-file-name) t
                                 (ntrm--regexp)))
         (at (seq-position files buffer-file-name)))
    (when (and at (cdr files))
      (find-alternate-file (nth (mod (+ at n) (length files)) files)))))

(defun ntrm-next () "Show the next image of the directory."
  (interactive) (ntrm--step 1))

(defun ntrm-previous () "Show the previous image of the directory."
  (interactive) (ntrm--step -1))

(defun ntrm--uncover ()
  (remove-overlays (point-min) (point-max) 'ntrm t))

(defun ntrm-as-text ()
  "Leave the picture and show the file's contents."
  (interactive)
  (let ((auto-mode-alist (rassq-delete-all 'ntrm-image-mode
                                           (copy-alist auto-mode-alist)))
        (magic-fallback-mode-alist nil))
    (normal-mode)
    ;; `image-mode' would only be the picture again
    (when (eq major-mode 'image-mode) (fundamental-mode))))

(defvar ntrm-image-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map "n" #'ntrm-next)
    (define-key map "p" #'ntrm-previous)
    (define-key map "o" #'ntrm-open-window)
    (define-key map "g" #'ntrm-refresh)
    (define-key map (kbd "C-c C-c") #'ntrm-as-text)
    map))

(define-derived-mode ntrm-image-mode special-mode "ntrm-image"
  "Major mode for an image file drawn by ntrm."
  (if (and (display-graphic-p) (not ntrm-graphical))
      (image-mode)
    (buffer-disable-undo)
    (setq-local cursor-type nil)
    (setq-local truncate-lines t)
    ;; the file's bytes stay in the buffer, unseen and untouched
    (let ((o (make-overlay (point-min) (point-max) nil nil t)))
      (overlay-put o 'ntrm t)
      (overlay-put o 'display
                   (propertize (concat (if buffer-file-name
                                           (file-name-nondirectory buffer-file-name)
                                         (buffer-name))
                                       "\n")
                               'face 'shadow)))
    (goto-char (point-min))
    (add-hook 'change-major-mode-hook #'ntrm--uncover nil t)
    (add-hook 'change-major-mode-hook #'ntrm--schedule nil t)
    (add-hook 'after-revert-hook #'ntrm--changed nil t)
    (add-hook 'kill-buffer-hook #'ntrm--schedule nil t)
    (ntrm--changed)))

;;; Pictures under links

(defvar-local ntrm--hidden nil)

(defun ntrm-inline-toggle ()
  "Hide or show the pictures under the links of this buffer."
  (interactive)
  (setq ntrm--hidden (not ntrm--hidden))
  (ntrm--changed))

(defvar ntrm-inline-mode-map
  (let ((map (make-sparse-keymap))
        ;; graphical frames keep the major mode's own command
        (item `(menu-item "" ntrm-inline-toggle
                          :filter ,(lambda (command)
                                     (unless (display-graphic-p) command)))))
    (define-key map (kbd "C-c C-x C-v") item)
    (define-key map (kbd "C-c C-x TAB") item)
    map))

;;;###autoload
(define-minor-mode ntrm-inline-mode
  "Draw the images a buffer links to, under the links."
  :lighter " ntrm"
  (if ntrm-inline-mode
      (progn
        (add-hook 'after-change-functions #'ntrm--schedule nil t)
        (add-hook 'kill-buffer-hook #'ntrm--schedule nil t)
        (add-hook 'change-major-mode-hook #'ntrm--inline-off nil t))
    (remove-hook 'after-change-functions #'ntrm--schedule t)
    (remove-hook 'kill-buffer-hook #'ntrm--schedule t)
    (remove-hook 'change-major-mode-hook #'ntrm--inline-off t))
  (ntrm--changed))

(defun ntrm--inline-off ()
  (ntrm-inline-mode -1))

(defun ntrm--inline-maybe ()
  (when (and ntrm-inline-automatically (ntrm--patterns)
             (not (string-prefix-p " " (buffer-name))))
    (ntrm-inline-mode 1)))

;;;###autoload
(define-minor-mode ntrm-mode
  "Show image files with ntrm."
  :global t
  :group 'ntrm
  (if ntrm-mode
      (let ((entry (cons (ntrm--regexp) #'ntrm-image-mode)))
        (add-to-list 'auto-mode-alist entry)
        (add-hook 'after-change-major-mode-hook #'ntrm--inline-maybe)
        (add-hook 'post-command-hook #'ntrm--changed)
        (add-hook 'window-scroll-functions #'ntrm--changed)
        (dolist (buffer (buffer-list))
          (with-current-buffer buffer (ntrm--inline-maybe)))
        (add-hook 'window-configuration-change-hook #'ntrm--changed)
        (add-hook 'window-size-change-functions #'ntrm--changed)
        (when (boundp 'window-buffer-change-functions)
          (add-hook 'window-buffer-change-functions #'ntrm--changed))
        (add-hook 'after-delete-frame-functions #'ntrm--changed)
        (add-hook 'kill-emacs-hook #'ntrm-stop-all)
        (add-function :after after-focus-change-function #'ntrm--changed)
        (ntrm--changed))
    (setq auto-mode-alist (rassq-delete-all 'ntrm-image-mode auto-mode-alist))
    (remove-hook 'after-change-major-mode-hook #'ntrm--inline-maybe)
    (remove-hook 'post-command-hook #'ntrm--changed)
    (remove-hook 'window-scroll-functions #'ntrm--changed)
    (dolist (buffer (buffer-list))
      (with-current-buffer buffer
        (when ntrm-inline-mode (ntrm-inline-mode -1))))
    (mapc #'delete-overlay ntrm--overlays)
    (setq ntrm--overlays nil)
    (remove-hook 'window-configuration-change-hook #'ntrm--changed)
    (remove-hook 'window-size-change-functions #'ntrm--changed)
    (remove-hook 'window-buffer-change-functions #'ntrm--changed)
    (remove-hook 'after-delete-frame-functions #'ntrm--changed)
    (remove-hook 'kill-emacs-hook #'ntrm-stop-all)
    (remove-function after-focus-change-function #'ntrm--changed)
    (ntrm-stop-all)))

(provide 'ntrm-mode)
;;; ntrm-mode.el ends here
