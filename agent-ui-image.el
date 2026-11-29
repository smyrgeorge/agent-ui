;;; agent-ui-image.el --- The image component  -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yorgos S.

;; Author: Yorgos S. <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-5
;; URL: https://github.com/smyrgeorge/agent-ui

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; Agent UI's image: a picture file (an Excalidraw drawing's
;; .excalidraw.svg too) shown in a graphic Emacs.
;;
;; At most the pane's width (WIDTH: a share of it) and HEIGHT lines, never
;; above its own size; in a terminal, a line naming it.  RET or a click opens
;; it (`agent-ui-open-file-function': the image viewer, Excalidraw for a
;; drawing).  A file that isn't there is said, not an error.
;;
;; From a URL: downloaded once in the background (curl) into
;; `agent-ui-image-cache-directory', named by its hash, its extension its
;; type's; then shown as a file.  Meanwhile, and if it fails, said in its place.

;;; Code:

(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-ui-canvas)

(declare-function image-supported-file-p "image")
(declare-function w32-shell-execute "ext:w32fns.c")

(defcustom agent-ui-open-file-function #'agent-ui-open-file
  "Opens a file a component shows (an image), given its name."
  :type 'function :group 'agent-ui)

;; OPENING A FILE IN A TERMINAL
;; A frame that shows no images (a terminal's) opened a PNG as its bytes,
;; in fundamental mode, "Display does not support images".  There, a
;; picture or a PDF opens in the system's viewer (open, xdg-open); any other
;; file, and every file in the GUI, in Emacs.
(defconst agent-ui--viewed-extensions
  '("png" "jpg" "jpeg" "gif" "webp" "svg" "bmp" "tif" "tiff" "ico" "avif" "heic" "pdf")
  "The files a frame showing no images opens in the system's viewer.")

(defun agent-ui--system-opener ()
  "The program opening a file in the system's viewer, or nil if none."
  (seq-find #'executable-find
            (pcase system-type
              ('darwin '("open"))
              ((or 'windows-nt 'cygwin 'ms-dos) nil)
              (_ '("xdg-open" "gio")))))

(defun agent-ui-open-file (file)
  "Open FILE, a component's: in Emacs, in another window.
In a frame that shows no images (a terminal), a picture or a PDF opens in
the system's viewer instead (see OPENING A FILE IN A TERMINAL)."
  (if (or (display-images-p)
          (not (member (downcase (or (file-name-extension file) "")) agent-ui--viewed-extensions)))
      (find-file-other-window file)
    (let ((opener (agent-ui--system-opener)))
      (cond
       ((fboundp 'w32-shell-execute) (w32-shell-execute "open" file))
       (opener
        (if (equal opener "gio")
            (call-process opener nil 0 nil "open" file)
          (call-process opener nil 0 nil file))
        (message "Opened %s in the system's viewer (this frame shows no images)"
                 (abbreviate-file-name file)))
       (t (user-error "This frame shows no images, and no viewer was found to open %s"
                      (abbreviate-file-name file)))))))

(defcustom agent-ui-image-cache-directory (locate-user-emacs-file "agent-ui/images/")
  "Where images from URLs are kept once downloaded."
  :type 'directory :group 'agent-ui)

(defvar agent-ui-image-fetch-function #'agent-ui-image-curl
  "Function downloading a URL into a file.
Then it calls back with nil, or an error message: called with URL,
FILE and the callback (tests replace it).")

(defvar agent-ui-image--fetches (make-hash-table :test #'equal)
  "URLs being downloaded (fetching), or that failed.
Failed: (:error MESSAGE :time TIME).")

(defvar agent-ui-image--files (make-hash-table :test #'equal)
  "URLs' downloaded files, by their cache file name without extension.
Each looked for in its folder once, then remembered (it was listed twice
each drawing); looked for again once it's gone.")

;; ====== FROM A URL ======

(defun agent-ui-image-curl (url file callback)
  "Download URL into FILE with curl, in the background.
Then CALLBACK with nil, or what went wrong."
  (if (not (executable-find "curl"))
      ;; Later: not inside the drawing that asked for it.
      (run-at-time 0 nil callback "curl is not installed")
    (let ((output (generate-new-buffer " *agent-ui-image*")))
      (make-process
       :name "agent-ui-image" :buffer output :noquery t :connection-type 'pipe
       ;; --globoff: its [] and {} as they are, not ranges (one URL, one
       ;; transfer); --: it's no option, whatever it starts with.
       :command (list "curl" "--silent" "--show-error" "--fail" "--location" "--globoff" "--max-time" "60"
                      "--max-filesize" "52428800" "--output" file "--" url)
       :sentinel (lambda (process _)
                   (unless (process-live-p process)
                     (let ((message (with-current-buffer output (string-trim (buffer-string))))
                           (status (process-exit-status process)))
                       (kill-buffer output)
                       (funcall callback
                                (cond ((= status 0) nil)
                                      ((string-empty-p message) (format "curl exited with %d" status))
                                      ;; curl's words, without its name and code.
                                      (t (replace-regexp-in-string
                                          "\\`\\(?:curl: \\)?([0-9]+) " "" message)))))))))))

(defun agent-ui-image--stem (url)
  "Return the cache file name of URL, without its extension."
  (expand-file-name (sha1 url) agent-ui-image-cache-directory))

(defun agent-ui-image--cached (url)
  "Return URL's image file, if it was downloaded.
Not its download still going, or cut short (its .part)."
  (let* ((stem (agent-ui-image--stem url))
         (file (gethash stem agent-ui-image--files)))
    (if (and file (file-exists-p file))
        file
      (remhash stem agent-ui-image--files)
      (when-let* (((file-directory-p agent-ui-image-cache-directory))
                  (file (seq-find (lambda (file) (not (string-suffix-p ".part" file)))
                                  (directory-files agent-ui-image-cache-directory t
                                                   (concat "\\`" (sha1 url) "\\.[a-z]+\\'")))))
        (puthash stem file agent-ui-image--files)))))

(defun agent-ui-image--shows-p (component url)
  "Non-nil if COMPONENT shows URL's image.
It, or a child of its (a panel's), or an option's (a compare's)."
  (or (and (equal (plist-get component :type) "image") (equal (plist-get component :url) url))
      (seq-some (lambda (child) (and (agent-ui--plist-p child) (agent-ui-image--shows-p child url)))
                (append (plist-get component :children)
                        (mapcar (lambda (option) (and (agent-ui--plist-p option) (plist-get option :component)))
                                (plist-get component :options))))))

(defun agent-ui-image--redraw (url)
  "Redraw the components showing URL's image, everywhere.
Marked dirty, drawn by the redraw timer; their animation's drawings
forgotten (`agent-ui-memo'): they showed it before."
  (dolist (canvas (agent-ui-canvases))
    (with-current-buffer canvas
      (agent-ui--dirty
       (cl-loop for id in agent-ui--order
                for entry = (gethash id agent-ui--entries)
                when (agent-ui-image--shows-p (agent-ui--entry-component entry) url)
                do (setf (agent-ui--entry-memo entry) nil)
                and collect id)))))

(defun agent-ui-image--fetched (url part error)
  "Handle the end of URL's download into PART.
ERROR is what went wrong (nil: none): kept under its type's
extension if it's an image; the components showing it redrawn."
  (let* ((type (and (not error) (file-exists-p part) (image-type-from-file-header part)))
         (error (or error (unless type "not an image"))))
    (if error
        (progn (puthash url (list :error error :time (float-time)) agent-ui-image--fetches)
               (ignore-error file-error (delete-file part)))
      (let ((file (concat (agent-ui-image--stem url) "."
                          (pcase type ('jpeg "jpg") ('xpm "xpm") (_ (symbol-name type))))))
        (rename-file part file t)
        (puthash (agent-ui-image--stem url) file agent-ui-image--files))
      (remhash url agent-ui-image--fetches))
    (agent-ui-image--redraw url)))

(defun agent-ui-image--fetch (url)
  "Start downloading URL, unless it is already."
  (unless (gethash url agent-ui-image--fetches)
    (puthash url 'fetching agent-ui-image--fetches)
    (make-directory agent-ui-image-cache-directory t)
    (let ((part (concat (agent-ui-image--stem url) ".part")))
      (condition-case err
          (funcall agent-ui-image-fetch-function url part
                   (lambda (error) (agent-ui-image--fetched url part error)))
        (error (agent-ui-image--fetched url part (error-message-string err)))))))

(defun agent-ui-image--source (props &optional fetch)
  "Return PROPS' image as (FILE . WHY), WHY why it isn't shown (nil: it is).
From a URL: its download, started if it isn't there, if FETCH (text
never shows it: its URL is named, nothing downloaded)."
  (let ((file (plist-get props :file))
        (url (plist-get props :url)))
    (cond
     ;; A regular file only: a FIFO's or a device's opening (to read its
     ;; type) blocks Emacs until a writer comes, C-g or not.
     (file (cons file (agent-ui-with-file-as-on-disk
                        (cond ((not (file-readable-p file)) "not found")
                              ((not (file-regular-p file)) "not a file")))))
     ((agent-ui-image--cached url) (cons (agent-ui-image--cached url) nil))
     ((not fetch) (cons nil nil))
     (t
      (agent-ui-image--fetch url)
      (let ((state (gethash url agent-ui-image--fetches)))
        (cons nil (if (eq state 'fetching)
                      "downloading…"
                    (format "couldn't download it: %s" (plist-get state :error)))))))))

;; ====== DRAWING ======

(defun agent-ui-image--open (file url)
  "Open the image: FILE, else URL in the browser."
  (if file (funcall agent-ui-open-file-function file) (browse-url url)))

(defun agent-ui-image--line (props ctx file &optional why)
  "Return the line naming PROPS' image, FILE, in a terminal.
WHY it isn't shown, CTX's width at most; its alt after it if it
fits there whole, else on lines under it, wrapped (it was cut with
…, its rest nowhere)."
  (let* ((url (plist-get props :url))
         (alt (plist-get props :alt))
         (width (plist-get ctx :width))
         (reason (if why (concat "  (" why ")") ""))
         ;; Its reason kept whole (cut from the right, it went first: "(not
         ;; fou…"), then its name, cut in its middle (8 columns at least),
         ;; then the alt, after it if it fits whole, else under it.
         (name (if url url (abbreviate-file-name file)))
         (room (- width 2 (string-width reason)))
         (name (agent-ui-truncate-middle name (max room (min 8 (string-width name)))))
         (left (- room (string-width name) 2))
         (beside (and alt (not (string-search "\n" alt)) (<= (string-width alt) left))))
    (concat
     (agent-ui-truncate
      (concat (propertize "▣ " 'face 'agent-ui-accent)
              (agent-ui-button name
                               (lambda () (agent-ui-image--open file url))
                               "RET: open the image")
              (if beside (concat "  " alt) "")
              (if why
                  (propertize reason 'face (if (string-prefix-p "couldn't" why) 'agent-ui-error 'agent-ui-muted))
                ""))
      width)
     (if (and alt (not (string-empty-p alt)) (not beside))
         (mapconcat (lambda (line) (concat "\n  " line))
                    (split-string (agent-ui-wrap alt (max 1 (- width 2))) "\n")
                    "")
       ""))))

(defun agent-ui-image--text (props ctx)
  "Draw image PROPS as text, as CTX says."
  (let ((source (agent-ui-image--source props)))
    (agent-ui-image--line props ctx (car source) (cdr source))))

(defun agent-ui-image--type (file)
  "Return FILE's image type, if Emacs shows it.
By its first bytes (a PNG named
\"shot\" is one, a text file named a.png isn't), else by its name for an
SVG (its <svg can come past them); nil if it's none."
  (let ((type (or (agent-ui-with-file-as-on-disk (image-type-from-file-header file))
                  (and (fboundp 'image-supported-file-p)
                       (eq (image-supported-file-p file) 'svg) 'svg))))
    (and type (image-type-available-p type) type)))

(defun agent-ui-image--gui (props ctx)
  "Draw image PROPS as an image, as CTX says."
  (let* ((source (agent-ui-image--source props t))
         (file (car source))
         (type (and file (not (cdr source)) (agent-ui-image--type file))))
    (cond
     ((cdr source) (agent-ui-image--line props ctx file (cdr source)))
     ((not type) (agent-ui-image--line props ctx file "not an image Emacs shows"))
     (t
      (let* ((width (round (* (plist-get ctx :width) (plist-get ctx :char-width)
                              (/ (plist-get props :width) 100.0))))
             (height (* (plist-get props :height) (plist-get ctx :line-height)))
             (image (agent-ui-image
                     (create-image file type nil :max-width width :max-height height :ascent 'center))))
        (concat (agent-ui-button (propertize " " 'display image)
                                 (lambda () (funcall agent-ui-open-file-function file))
                                 (format "%s: RET opens it" (or (plist-get props :url) (abbreviate-file-name file))))
                ;; Its alt under it, wrapped to the width (it ran past it).
                (if-let* ((alt (plist-get props :alt)))
                    (concat "\n" (propertize (agent-ui-wrap alt (plist-get ctx :width)) 'face 'agent-ui-muted))
                  "")))))))

(agent-ui-define image
  "An image, from a file or a URL, shown in a graphic Emacs.
FILE (PNG, JPEG, GIF, WebP, SVG; an Excalidraw drawing's .excalidraw.svg
too; relative to your directory) or URL (downloaded once, kept), at most
WIDTH percent of the pane wide and HEIGHT lines high (never above its own
size); in a terminal, a line naming it.  RET opens it."
  :props ((file file "The image file (or give url)")
          (url string "The image's web address, http(s) (or give file)")
          (alt string "What it shows (said under it; a terminal's only text)")
          (width integer "At most this percentage of the pane's width" :default 100)
          (height integer "At most so many lines high" :default 20))
  :example (:title "The login page" :file "screenshots/login.png" :alt "After the fix" :width 60)
  :check (lambda (props)
           (let ((file (plist-get props :file)) (url (plist-get props :url)))
             (unless (xor file url)
               (agent-ui--fail "image: give file or url, one of them"))
             (when (and url (not (string-match-p "\\`https?://[^ \t\n]+\\'" url)))
               (agent-ui--fail "image: url is an http(s) address, not %s (a file of yours: file)"
                               (agent-ui--show-value url))))
           (unless (<= 1 (plist-get props :width) 100)
             (agent-ui--fail "image: width is a percentage, 1 to 100"))
           (unless (<= 1 (plist-get props :height) 200)
             (agent-ui--fail "image: height is lines, 1 to 200"))
           props)
  ;; Shown again: a download that failed tried again (not more than every 30s).
  :prepare (lambda (component)
             (let* ((url (plist-get component :url))
                    (state (and url (gethash url agent-ui-image--fetches))))
               (when (and (consp state) (> (- (float-time) (plist-get state :time)) 30))
                 (remhash url agent-ui-image--fetches)))
             component)
  :text #'agent-ui-image--text
  :gui #'agent-ui-image--gui)


(provide 'agent-ui-image)

;;; agent-ui-image.el ends here
