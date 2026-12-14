;;; agent-ui-snapshot.el --- Components as images and text, for the conversation  -*- lexical-binding: t; -*-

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

;; Agent UI's components in the conversation.
;;
;; agent-shell owns its buffer's text, so a component isn't put there: it goes
;; the ways agent-shell already has.
;; - From the agent: `agent-ui snapshot ID' saves the component as it's drawn,
;;   without its buttons (they'd do nothing in an image: they stay on the
;;   canvas), an SVG image (its text in its colours, a chart's own SVG), in the
;;   session's .agent-shell/images/, and replies with a Markdown image link
;;   for its reply: agent-shell shows it inline, and its transcript keeps it.
;; - From you: a in a canvas puts the component at point into its session's
;;   prompt, as text the agent reads (`agent-ui-send-component').

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(autoload 'url-filename "url-parse")
(autoload 'url-generic-parse-url "url-parse")
(autoload 'url-host "url-parse")
(autoload 'url-target "url-parse")
(autoload 'mailcap-file-name-to-mime-type "mailcap")
(autoload 'xml-escape-string "xml")
;; Its links opened from anywhere (browse-url), in a canvas: all of Agent
;; UI's parts.
(require 'agent-ui-parts)

(declare-function image-size "ext:image.c")
;; Only in an Emacs built for graphical frames: called after display-graphic-p.
(declare-function imagep "ext:image.c")

(defvar browse-url-handlers)

;; ====== VARIABLES ======

(defcustom agent-ui-snapshot-directory ".agent-shell/images/"
  "Where snapshots go, relative to the agent's directory.
It is agent-shell's transcripts' folder, kept out of git."
  :type 'string :group 'agent-ui)

(defcustom agent-ui-pdf-directory ".agent-shell/pdf/"
  "Where a canvas's PDF goes (`agent-ui-export-pdf').
Relative to its directory (its session's; kept out of git with
agent-shell's transcripts).  A project
dashboard's goes beside its file."
  :type 'string :group 'agent-ui)

(defcustom agent-ui-snapshot-width 80
  "The width snapshots are drawn at, in columns, at most.
Narrower to fit their session's window (`agent-ui-snapshot--width')."
  :type 'natnum :group 'agent-ui)

;; ====== TEXT AS SVG ======

(defun agent-ui-snapshot--color (face attribute fallback)
  "Return FACE's ATTRIBUTE (:foreground, :background) as a colour.
FACE is a face, a list of them or a plist; FALLBACK where it has none."
  (let ((color (cond
                ((null face) nil)
                ((and (symbolp face) (facep face)) (face-attribute face attribute nil t))
                ((and (consp face) (keywordp (car face))) (plist-get face attribute))
                ((consp face) (seq-some (lambda (f) (let ((c (agent-ui-snapshot--color f attribute nil)))
                                                      (and c (not (equal c fallback)) c)))
                                        face)))))
    (if (and (stringp color) (not (string-prefix-p "unspecified" color)))
        color
      fallback)))

(defun agent-ui-snapshot--css (color)
  "Return COLOR as an SVG reads it.
#RRGGBB as it is, a name Emacs knows as the #RRGGBB it shows (a
terminal's theme gives names: brightblack isn't CSS's, and its text was
drawn black), else as it is."
  (if (or (not (stringp color)) (string-prefix-p "#" color))
      color
    (if-let* ((rgb (color-name-to-rgb color)))
        (apply #'color-rgb-to-hex (append rgb '(2)))
      color)))

;; IN A TERMINAL
;; A picture of what a terminal draws (a snapshot, a PDF made there): its
;; cells are a column and a line, 1 pixel each to an SVG (a PDF of 1-pixel
;; letters); it's drawn with cells of `agent-ui-snapshot--text-cell'.
(defconst agent-ui-snapshot--text-cell '(8 . 17)
  "A character cell's width and height in pixels, in a picture.
That's a picture of text drawn for a terminal (see IN A TERMINAL).")

(defun agent-ui-snapshot--sized (ctx)
  "Return CTX, its cells a picture's.
A terminal's (not graphic) given `agent-ui-snapshot--text-cell' (see IN
A TERMINAL); the GUI's as it is."
  (if (plist-get ctx :graphic)
      ctx
    (plist-put (plist-put (copy-sequence ctx) :char-width (car agent-ui-snapshot--text-cell))
               :line-height (cdr agent-ui-snapshot--text-cell))))

(defun agent-ui-snapshot--bold-p (face)
  "Return non-nil if FACE (a face, a list of them or a plist) is bold."
  (cond ((null face) nil)
        ((and (symbolp face) (facep face)) (memq (face-attribute face :weight nil t) '(bold semi-bold extra-bold ultra-bold)))
        ((and (consp face) (keywordp (car face))) (memq (plist-get face :weight) '(bold semi-bold)))
        ((consp face) (seq-some #'agent-ui-snapshot--bold-p face))))

(defun agent-ui-snapshot--runs (line)
  "LINE's runs of the same face: (TEXT . FACE)."
  (let ((pos 0) (runs nil))
    (while (< pos (length line))
      (let ((next (or (next-single-property-change pos 'face line) (length line))))
        (push (cons (substring-no-properties line pos next) (get-text-property pos 'face line)) runs)
        (setq pos next)))
    (nreverse runs)))

(defconst agent-ui-snapshot--blocks
  '((?█ . 1.0) (?▉ . 0.875) (?▊ . 0.75) (?▋ . 0.625) (?▌ . 0.5) (?▍ . 0.375) (?▎ . 0.25) (?▏ . 0.125))
  "Block characters (a bar's), drawn as rectangles: glyphs leave gaps.")

(defconst agent-ui-snapshot--lines
  '((?─ . (left right)) (?│ . (up down)) (?┼ . (up down left right))
    (?├ . (up down right)) (?┤ . (up down left)) (?┬ . (down left right)) (?┴ . (up left right))
    (?┌ . (down right)) (?┐ . (down left)) (?└ . (up right)) (?┘ . (up left))
    (?╴ . (left)) (?╵ . (up)) (?╶ . (right)) (?╷ . (down))
    (?╭ . (curve down right)) (?╮ . (curve down left)) (?╰ . (curve up right)) (?╯ . (curve up left)))
  "Box-drawing characters (borders', tables', axes'), drawn as lines.
From their cell's centre to its sides: a font's glyphs fall short of the
line's height, leaving gaps between lines, and a run of them drifts off
the columns.  A corner with curve: a quarter curve between its two
sides.")

(defun agent-ui-snapshot--line-path (char col y cw lh &optional height)
  "Return CHAR's (in `agent-ui-snapshot--lines') lines as SVG path data.
They are in column COL of the line at Y, CW a column wide, LH a line
high.  Its vertical ones as long as the line's HEIGHT \(default LH:
taller beside an image), its horizontal ones at LH's middle."
  (let* ((sides (cdr (assq char agent-ui-snapshot--lines)))
         (x0 (+ cw (* col cw)))
         (cx (+ x0 (/ cw 2.0)))
         (cy (+ y (/ lh 2.0)))
         (ends `((up ,cx ,y) (down ,cx ,(+ y (or height lh))) (left ,x0 ,cy) (right ,(+ x0 cw) ,cy))))
    (if (eq (car sides) 'curve)
        (pcase-let ((`(,_ ,ax ,ay) (assq (nth 1 sides) ends))
                    (`(,_ ,bx ,by) (assq (nth 2 sides) ends)))
          (format "M%.1f %.1fQ%.1f %.1f %.1f %.1f" ax ay cx cy bx by))
      (mapconcat (lambda (side)
                   (pcase-let ((`(,_ ,x ,y) (assq side ends)))
                     (format "M%.1f %.1fL%.1f %.1f" cx cy x y)))
                 sides ""))))

(defun agent-ui-snapshot--run (text col y color bold cw lh &optional height)
  "Return TEXT, a run in COLOR from column COL on the line at Y, as SVG.
BOLD, CW and LH are the weight, a column's width and a line's height.
Its block characters as rectangles (full ones joined), ░ a faint cell,
its box-drawing ones as lines (`agent-ui-snapshot--lines', down to the
line's HEIGHT), the rest text."
  (let ((parts nil) (pending "") (pending-col col) (bar-start nil) (bar-cells 0) (lines "")
        ;; In attributes: escaped, whatever it is.
        (color (xml-escape-string (format "%s" color))))
    (cl-flet ((flush-text ()
                ;; Word by word, each at its column: no viewer's way with
                ;; spaces (some collapse them) moves anything.
                (let ((start 0) (column pending-col))
                  (while (string-match "[^ ]+" pending start)
                    ;; Its bounds first: escaping it changes the match data.
                    (let* ((word-start (match-beginning 0))
                           (word-end (match-end 0))
                           (word (substring pending word-start word-end)))
                      (cl-incf column (string-width (substring pending start word-start)))
                      ;; Its cells' width exactly: a font's glyphs a little
                      ;; wider than the cells would push a long run (a
                      ;; border's) past its end.
                      (push (format "<text x=\"%d\" y=\"%d\" fill=\"%s\"%s%s>%s</text>"
                                    (+ cw (* column cw)) (+ y (round (* 0.78 lh))) color
                                    (if (> (string-width word) 1)
                                        (format " textLength=\"%d\" lengthAdjust=\"spacingAndGlyphs\""
                                                (* cw (string-width word)))
                                      "")
                                    (if bold " font-weight=\"bold\"" "") (xml-escape-string word))
                            parts)
                      (cl-incf column (string-width word))
                      (setq start word-end))))
                (setq pending ""))
              (flush-bar ()
                (when bar-start
                  (push (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\"/>"
                                (+ cw (* bar-start cw)) (+ y (round (* 0.15 lh))) (* bar-cells cw)
                                (round (* 0.7 lh)) color)
                        parts)
                  (setq bar-start nil bar-cells 0))))
      (dolist (c (string-to-list text))
        (let ((block (cdr (assq c agent-ui-snapshot--blocks))))
          (cond
           ((eql block 1.0)
            (flush-text)
            (unless bar-start (setq bar-start col))
            (cl-incf bar-cells))
           (block
            (flush-text) (flush-bar)
            (push (format "<rect x=\"%d\" y=\"%d\" width=\"%.1f\" height=\"%d\" fill=\"%s\"/>"
                          (+ cw (* col cw)) (+ y (round (* 0.15 lh))) (* block cw) (round (* 0.7 lh)) color)
                  parts))
           ((assq c agent-ui-snapshot--lines)
            (flush-text) (flush-bar)
            (setq lines (concat lines (agent-ui-snapshot--line-path c col y cw lh height))))
           ((eq c ?░)
            (flush-text) (flush-bar)
            (push (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\" fill-opacity=\"0.25\"/>"
                          (+ cw (* col cw)) (+ y (round (* 0.15 lh))) cw (round (* 0.7 lh)) color)
                  parts))
           (t
            (flush-bar)
            (when (string-empty-p pending) (setq pending-col col))
            (setq pending (concat pending (string c))))))
        (cl-incf col (char-width c)))
      (flush-text)
      (flush-bar)
      (unless (string-empty-p lines)
        (push (format "<path d=\"%s\" stroke=\"%s\" stroke-width=\"1\" fill=\"none\"/>" lines color)
              parts)))
    (string-join (nreverse parts))))

(defun agent-ui-snapshot--svg-size (data)
  "The width and height an SVG's DATA says: (W . H)."
  ;; Its first width and height in its first tag: [^>]* to its end, then
  ;; back, took 14 microseconds an svg-print's tag (its xmlns after them), a
  ;; panel's sides measured on each line of each frame.
  (when (string-match "<svg[^>]*?[[:space:]]width=\"\\([0-9.]+\\)\"[^>]*?[[:space:]]height=\"\\([0-9.]+\\)\"" data)
    (cons (string-to-number (match-string 1 data)) (string-to-number (match-string 2 data)))))

(defun agent-ui-snapshot--image-file (display)
  "Return an image DISPLAY from a file as an SVG <image> at its shown size.
An image component's: (SVG . (W . H)); nil if it isn't one, or its size
can't be had."
  (let* ((props (cdr display))
         (file (plist-get props :file))
         (size (and file (file-readable-p file) (display-graphic-p) (imagep display)
                    (image-size display t))))
    (when size
      (let ((mime (or (cdr (assoc (downcase (or (file-name-extension file) ""))
                                  '(("svg" . "image/svg+xml") ("png" . "image/png") ("jpg" . "image/jpeg")
                                    ("jpeg" . "image/jpeg") ("gif" . "image/gif") ("webp" . "image/webp"))))
                      (mailcap-file-name-to-mime-type file)
                      "image/png")))
        (cons (format "<image width=\"%d\" height=\"%d\" href=\"data:%s;base64,%s\"/>"
                      (car size) (cdr size) mime
                      (with-temp-buffer
                        (set-buffer-multibyte nil)
                        (insert-file-contents-literally file)
                        (base64-encode-region (point-min) (point-max) t)
                        (buffer-string)))
              size)))))

(defun agent-ui-snapshot--line-height (line lh)
  "How high LINE is drawn: LH, or its tallest image's height."
  (let ((height lh) (pos 0))
    (while (< pos (length line))
      (let ((display (get-text-property pos 'display line)))
        ;; A slice of an image (a tall one in a bordered panel): its height.
        (pcase display
          (`((slice ,_ ,_ ,_ ,h) . ,_) (setq height (max height (round h)))))
        (when (eq (car-safe display) 'image)
          (let ((size (if-let* ((data (plist-get (cdr display) :data)))
                          (agent-ui-snapshot--svg-size data)
                        (and (display-graphic-p) (imagep display) (image-size display t)))))
            (when size (setq height (max height (round (cdr size))))))))
      (setq pos (or (next-single-property-change pos 'display line) (length line))))
    height))

(defun agent-ui-snapshot-svg (text ctx)
  "Return TEXT, a component's drawing, as an SVG document (a string).
Each line in its faces' colours, on the theme's background; a line
that's an SVG image (a chart's) that image.  CTX: its :width (columns),
:char-width, :line-height; :transparent, no background of its own: drawn
in a canvas (a panel row's children), on the buffer's, which may not be
the theme's (solaire-mode's, darker)."
  (let* ((cw (plist-get ctx :char-width))
         (lh (plist-get ctx :line-height))
         (fg (agent-ui-snapshot--css (agent-ui-snapshot--color 'default :foreground "#bbc2cf")))
         (bg (agent-ui-snapshot--css (agent-ui-snapshot--color 'default :background "#282c34")))
         (family (let ((f (face-attribute 'default :family nil t)))
                   (if (and (stringp f) (not (member f '("default" "unspecified")))) f "monospace")))
         (pad cw)
         (y pad)
         (width (+ (* 2 pad) (* cw (max 1 (apply #'max (mapcar #'string-width (split-string text "\n")))))))
         (parts nil))
    (dolist (line (split-string text "\n"))
      ;; A line's parts, an image's (a chart's SVG, nested; an image file's,
      ;; embedded) or text's, each at its column: an image in a bordered
      ;; panel's line is where it's shown, beside the border.
      (let ((col 0) (height (agent-ui-snapshot--line-height line lh)) (pos 0) (spans nil))
        (while (< pos (length line))
          (let* ((next (or (next-single-property-change pos 'display line) (length line)))
                 (display (get-text-property pos 'display line))
                 (image (eq (car-safe display) 'image))
                 (data (and image (eq (plist-get (cdr display) :type) 'svg) (plist-get (cdr display) :data)))
                 (size (and data (agent-ui-snapshot--svg-size data)))
                 (file (and image (not data) (agent-ui-snapshot--image-file display)))
                 (x (+ pad (* col cw))))
            (cond
             ;; A slice of an SVG: the SVG in a box of the slice's size,
             ;; moved up to it (a box clips what's outside it).
             ((and (eq (car-safe (car-safe display)) 'slice)
                   (eq (plist-get (cdr (cadr display)) :type) 'svg))
              (pcase-let ((`(slice ,sx ,sy ,sw ,sh) (car display)))
                (push (format "<svg x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\"><g transform=\"translate(%d %d)\">%s</g></svg>"
                              x y sw sh (- sx) (- sy) (plist-get (cdr (cadr display)) :data))
                      spans)
                (cl-incf col (ceiling sw cw))))
             (size
              (push (replace-regexp-in-string "\\`<svg " (format "<svg x=\"%d\" y=\"%d\" " x y) data) spans)
              (cl-incf col (ceiling (car size) cw)))
             (file
              (push (format "<g transform=\"translate(%d %d)\">%s</g>" x y (car file)) spans)
              (cl-incf col (ceiling (cadr file) cw)))
             ;; A filler after an image, to its last column's end (a
             ;; panel's): counted in the image's columns already.
             ((eq (car-safe display) 'space))
             (t
              (dolist (run (agent-ui-snapshot--runs (substring line pos next)))
                ;; A run on a colour of its own (a GUI bar's): that colour.
                (let ((back (agent-ui-snapshot--css (agent-ui-snapshot--color (cdr run) :background nil))))
                  (when (and back (not (equal back bg)))
                    (push (format "<rect x=\"%d\" y=\"%d\" width=\"%d\" height=\"%d\" fill=\"%s\"/>"
                                  (+ pad (* col cw)) (+ y (round (* 0.15 lh)))
                                  (* cw (string-width (car run))) (round (* 0.7 lh))
                                  (xml-escape-string (format "%s" back)))
                          spans)))
                (push (agent-ui-snapshot--run (car run) col y
                                              (agent-ui-snapshot--css (agent-ui-snapshot--color (cdr run) :foreground fg))
                                              (agent-ui-snapshot--bold-p (cdr run)) cw lh height)
                      spans)
                (cl-incf col (string-width (car run))))))
            (setq pos next)))
        (push (string-join (nreverse spans)) parts)
        (setq width (max width (+ (* 2 pad) (* col cw))))
        (cl-incf y height)))
    (let ((height (+ y pad)))
      (concat (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" font-family=\"%s\" font-size=\"%d\" font-weight=\"%s\" xml:space=\"preserve\" style=\"white-space:pre\">"
                      width height (xml-escape-string family) (round (* 0.8 lh)) agent-ui-svg-font-weight)
              (unless (plist-get ctx :transparent)
                (format "<rect width=\"100%%\" height=\"100%%\" rx=\"6\" fill=\"%s\"/>" bg))
              (string-join (nreverse parts))
              "</svg>"))))

;; ====== TEXT IN A TERMINAL'S COLOURS ======

(defun agent-ui--ansi-rgb (color)
  "COLOR (#RRGGBB, or a name) as \"R;G;B\", 0 to 255; nil if unknown.
#RRGGBB read as it is: `color-name-to-rgb' gives what the selected frame
shows, a terminal's 8 colours in one."
  (cond
   ((and (stringp color) (string-match "\\`#\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\([[:xdigit:]]\\{2\\}\\)\\'" color))
    (mapconcat (lambda (i) (number-to-string (string-to-number (match-string i color) 16))) '(1 2 3) ";"))
   ((stringp color)
    (when-let* ((rgb (color-name-to-rgb color)))
      (mapconcat (lambda (x) (number-to-string (round (* 255 x)))) rgb ";")))))

(defun agent-ui-ansi (text)
  "TEXT with its faces as ANSI codes (24-bit colour, bold), for a terminal:
the theme's colours; text in the default face as the terminal has it."
  (let ((fg (agent-ui-snapshot--color 'default :foreground nil))
        (bg (agent-ui-snapshot--color 'default :background nil)))
    (mapconcat
     (lambda (run)
       (let* ((face (cdr run))
              (fore (agent-ui-snapshot--color face :foreground fg))
              (back (agent-ui-snapshot--color face :background bg))
              (codes (delq nil (list (and (agent-ui-snapshot--bold-p face) "1")
                                     (and fore (not (equal fore fg))
                                          (when-let* ((rgb (agent-ui--ansi-rgb fore))) (concat "38;2;" rgb)))
                                     (and back (not (equal back bg))
                                          (when-let* ((rgb (agent-ui--ansi-rgb back))) (concat "48;2;" rgb)))))))
         (if codes
             (concat "\e[" (string-join codes ";") "m" (car run) "\e[0m")
           (car run))))
     ;; Run by run, a line at a time: each run's colour ends with it, so a
     ;; line's end leaves the terminal's own.
     (let ((runs nil) (first t))
       (dolist (line (split-string text "\n"))
         (unless first (push (cons "\n" nil) runs))
         (setq first nil)
         (dolist (run (agent-ui-snapshot--runs line)) (push run runs)))
       (nreverse runs))
     "")))

;; ====== A SNAPSHOT ======

(defun agent-ui-snapshot--width (canvas)
  "Return the width a snapshot of CANVAS's is drawn at.
`agent-ui-snapshot-width', narrower to fit its session's window, its
padding too (`agent-shell' scales an image down to its window: drawn at 80
columns, a 40-column session showed it at half size); 20 at least."
  (let* ((session (buffer-local-value 'agent-ui--session-buffer (agent-ui--buffer canvas)))
         (window (and (buffer-live-p session) (get-buffer-window session t))))
    (if window
        ;; A column short, as the canvas, and its padding's two.
        (max 20 (min agent-ui-snapshot-width (- (window-max-chars-per-line window) 3)))
      agent-ui-snapshot-width)))

(cl-defun agent-ui-snapshot (id &key canvas directory)
  "Save component ID of CANVAS as it's drawn (at `agent-ui-snapshot--width').
An SVG file in DIRECTORY's `agent-ui-snapshot-directory' (DIRECTORY: the
agent's, else the current one).
Returns (:file FILE :markdown \"![TITLE](FILE)\")."
  (let* ((component (agent-ui-get id :canvas canvas))
         (frame (selected-frame))
         ;; Still: its buttons would do nothing in the conversation.
         (ctx (agent-ui-snapshot--sized
               (agent-ui-context :width (agent-ui-snapshot--width canvas) :graphic (display-graphic-p frame)
                                 :char-width (frame-char-width frame) :line-height (frame-char-height frame)
                                 :still t)))
         (dir (expand-file-name agent-ui-snapshot-directory (or directory default-directory)))
         (stem (format "agent-ui-%s-%s" id (format-time-string "%Y%m%d-%H%M%S")))
         ;; Two in a second (a change between them): another name, not over it.
         (file (let ((n 1) (f (expand-file-name (concat stem ".svg") dir)))
                 (while (file-exists-p f)
                   (setq f (expand-file-name (format "%s-%d.svg" stem (cl-incf n)) dir)))
                 f))
         (title (or (plist-get component :title) id)))
    (make-directory dir t)
    (let ((coding-system-for-write 'utf-8))
      ;; Drawn in its canvas, its id given: as it's shown.
      (write-region (agent-ui-snapshot-svg (agent-ui--in canvas
                                             (agent-ui-render component (plist-put (copy-sequence ctx) :id id)))
                                           ctx)
                    nil file nil 'silent))
    (list :file file :markdown (format "![%s](%s)" (string-replace "]" ")" title) file))))

;; ====== AS A PDF ======
;; `agent-ui-export-pdf' in a canvas (a session's view, a project dashboard): what it shows now,
;; as it draws it (its window's width), its components still (no buttons: a
;; page can't press them), made an SVG (`agent-ui-snapshot-svg'), then a
;; one-page vector PDF by rsvg-convert, in the theme's colours.  A session's
;; canvas's in its directory's `agent-ui-pdf-directory', CANVAS-DATE-TIME.pdf;
;; a project dashboard's beside its file (`agent-ui-dashboard-pdf-file').

(defvar agent-ui-pdf-program "rsvg-convert"
  "The program making a canvas's SVG a PDF (librsvg's).")

(declare-function agent-ui-dashboard-pdf-file "agent-ui-dashboards")
(declare-function agent-ui-dashboards--name "agent-ui-dashboards" (cl-x) t)

(defun agent-ui-pdf-unique-file (name dir)
  "Return a PDF in DIR named after NAME, not there yet.
It is NAME-YYYYMMDD-HHMMSS.pdf; another in the same second:
NAME-...-2.pdf."
  (let* ((stem (expand-file-name (format "%s-%s" name (format-time-string "%Y%m%d-%H%M%S")) dir))
         (pdf (concat stem ".pdf"))
         (n 1))
    (while (file-exists-p pdf)
      (setq pdf (format "%s-%d.pdf" stem (cl-incf n))))
    pdf))

(defun agent-ui-pdf-file (canvas)
  "Return where CANVAS's PDF goes now.
A project dashboard's beside its file, any other's in its directory's
`agent-ui-pdf-directory', named after it (\"Claude / ask\":
Claude-ask-DATE-TIME.pdf)."
  (let ((buffer (agent-ui--buffer canvas)))
    (if-let* ((dashboard (buffer-local-value 'agent-ui-dashboards--state buffer)))
        (agent-ui-dashboard-pdf-file dashboard)
      (agent-ui-pdf-unique-file
       (let ((name (replace-regexp-in-string "[^[:alnum:]._]+" "-" (string-remove-prefix "Agent UI: " (buffer-name buffer)))))
         (string-trim (if (string-empty-p name) "canvas" name) "-+" "-+"))
       (expand-file-name agent-ui-pdf-directory (buffer-local-value 'default-directory buffer))))))

(defun agent-ui-export-pdf (&optional canvas)
  "CANVAS (the one here), as it shows now, saved as a PDF.
See `agent-ui-pdf-file' for where.  Returns its file."
  (interactive)
  (let ((buffer (cond (canvas (agent-ui--buffer canvas))
                      ((derived-mode-p 'agent-ui-canvas-mode) (current-buffer))
                      (t (user-error "Not an Agent UI canvas: in one, this saves it as a PDF")))))
    (unless (executable-find agent-ui-pdf-program)
      (user-error "Exporting a PDF needs %s (librsvg: brew install librsvg, apt install librsvg2-bin)" agent-ui-pdf-program))
    (let ((order (buffer-local-value 'agent-ui--order buffer)))
      (unless order
        (user-error "Nothing to export: this canvas shows nothing"))
      ;; Its cells a picture's in a terminal (see IN A TERMINAL).
      (let* ((ctx (agent-ui-snapshot--sized (plist-put (with-current-buffer buffer (agent-ui--context)) :still t)))
             (text (mapconcat (lambda (id)
                                (agent-ui--in buffer
                                  (agent-ui-render (agent-ui-get id :canvas buffer)
                                                   (plist-put (copy-sequence ctx) :id id))))
                              ;; A blank line between them, as on the canvas.
                              order "\n\n"))
             (pdf (agent-ui-pdf-file buffer))
             (svg (make-temp-file "agent-ui-" nil ".svg"))
             (dashboard (buffer-local-value 'agent-ui-dashboards--state buffer)))
        (make-directory (file-name-directory pdf) t)
        (unwind-protect
            (progn
              (let ((coding-system-for-write 'utf-8))
                (write-region (agent-ui-snapshot-svg text ctx) nil svg nil 'silent))
              (with-temp-buffer
                (unless (eql 0 (call-process agent-ui-pdf-program nil t nil "-f" "pdf" "-o" pdf svg))
                  (user-error "No PDF made: %s" (string-trim (buffer-string))))))
          (delete-file svg))
        (message "%s exported: %s"
                 (if dashboard (format "Dashboard %s" (agent-ui-dashboards--name dashboard)) (buffer-name buffer))
                 (abbreviate-file-name pdf))
        pdf))))

;; ====== INTO THE PROMPT ======

(defun agent-ui-component-as-text (id &optional canvas)
  "Component ID of CANVAS as the agent reads it in a prompt."
  (let ((component (agent-ui-get id :canvas canvas)))
    (format "Agent UI component %s (%s), as it's shown:\n```text\n%s\n```\n"
            (agent-ui-key-id id) (plist-get component :type)
            (substring-no-properties (agent-ui-render component (agent-ui-context :width agent-ui-snapshot-width))))))

(defun agent-ui-send-component ()
  "Put the component at point into the prompt of the canvas's session.
As text the agent reads."
  (interactive)
  (let* ((id (agent-ui--component-at-point))
         (shell (if (fboundp 'agent-ui--key-session)
                    (agent-ui--key-session (current-buffer) id)
                  (and (boundp 'agent-ui--session-buffer) agent-ui--session-buffer))))
    (unless (buffer-live-p shell)
      (user-error "This canvas has no agent-shell session"))
    (unless (fboundp 'agent-shell-insert)
      (user-error "The agent-shell package isn't loaded"))
    (agent-shell-insert :text (agent-ui-component-as-text id (current-buffer)) :shell-buffer shell)))

(declare-function agent-shell-insert "agent-shell")

;; ====== LINKS ======
;; agent-ui://canvas/NAME#ID, in the agent's reply ([the build](...)): a
;; link agent-shell draws, and opens with `browse-url'; its handler here shows
;; the canvas's pane, selected, the cursor on component ID.

(defun agent-ui-open-link (url &rest _)
  "Open URL, an agent-ui:// link (see LINKS above).
Its canvas's pane shown and selected, the cursor on its component.  A
`browse-url' handler."
  (let* ((parsed (url-generic-parse-url url))
         (name (decode-coding-string (url-unhex-string (string-remove-prefix "/" (url-filename parsed))) 'utf-8))
         (id (and (url-target parsed)
                  (decode-coding-string (url-unhex-string (url-target parsed)) 'utf-8)))
         ;; Its own, or the one it's shown in a section of: its component's key.
         (target (ignore-error agent-ui-error (agent-ui--target name)))
         (canvas (car target))
         (id (and id (agent-ui--key id (nth 1 target)))))
    (unless (and (equal (url-host parsed) "canvas") canvas)
      (user-error "Agent UI: no canvas %s (closed?)" name))
    (when (and id (nth 1 target))
      (ignore-error agent-ui-error (agent-ui-reveal id canvas)))
    (let ((window (or (get-buffer-window canvas)
                      (progn (agent-ui-display canvas)
                             (get-buffer-window canvas)))))
      (when window
        (select-window window))
      (with-current-buffer canvas
        (let ((pos (and id (agent-ui--component-start canvas id))))
          (when pos
            (goto-char pos)
            (when window
              (set-window-point window pos)
              (set-window-start window (save-excursion (goto-char pos) (line-beginning-position)))))))
      canvas)))

;; In `browse-url-handlers', by `agent-ui-mode' (agent-ui.el).


(provide 'agent-ui-snapshot)

;;; agent-ui-snapshot.el ends here
