;;; agent-ui-heatmap.el --- The heatmap component  -*- lexical-binding: t; -*-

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

;; Agent UI's heatmap: a grid of cells coloured by their values.
;;
;; ROWS and COLUMNS (labels), VALUES a row of cells for each row: a number,
;; coloured on a scale from the lowest to the highest (SCALE "blue": low
;; faint, high strong; "green-red": low good, high bad; "red-green": the
;; other way), or a word coloured by its state (passed, failed, flaky,
;; skipped...; STATES gives words colours of their own: working success,
;; closed faint), or null (empty).  Text: blocks, a word's in its state's
;; face (faint: ░ in the muted one), a number's level its glyph too (░▒▓█:
;; it reads in a terminal of 8 colours), a legend under them; GUI: SVG
;; cells with their values.  A test's results by OS and version, flaky
;; tests by day, agents' hours (working, waiting on you, idle, closed).
;;
;;              mon tue wed
;;   lexer      ███ ███ ███
;;   checker    ███ ░░░ ▓▓▓
;;
;; COMPACT: many cells (a day's hours, a month's days) as small even tiles,
;; a line a row, nothing written in them: what each says on hover (HELP,
;; else its row, column and value).  The rows' labels are text, with their
;; faces.  In the GUI each tile is an image over the characters a terminal
;; shows; an empty cell a tile next to the background, a faint word's a
;; dash, so that nothing there and not there at all are told apart.
;;
;;              21    00    03
;;   builder    ▓▓ ·· ██ ╌╌ ╌╌ ▒▒
;;   reviewer   ·· ░░ ▒▒ ╌╌ ╌╌ ··

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(autoload 'color-name-to-rgb "color")
(autoload 'color-rgb-to-hex "color")
(autoload 'svg-create "svg")
(autoload 'svg-rectangle "svg")
(autoload 'svg-text "svg")
(autoload 'svg--append "svg")
(autoload 'dom-node "dom")
(require 'agent-ui-core)
(require 'agent-ui-chart)

(defconst agent-ui-heatmap--states
  '(("passed" . agent-ui-success) ("pass" . agent-ui-success) ("ok" . agent-ui-success)
    ("failed" . agent-ui-error) ("fail" . agent-ui-error) ("error" . agent-ui-error)
    ("flaky" . agent-ui-warning) ("slow" . agent-ui-warning)
    ("skipped" . agent-ui-muted) ("pending" . agent-ui-muted))
  "Cells reading so: their colour.")

(defconst agent-ui-heatmap--faces
  '(("plain" . default) ("muted" . agent-ui-muted) ("faint" . faint) ("accent" . agent-ui-accent)
    ("success" . agent-ui-success) ("warning" . agent-ui-warning) ("error" . agent-ui-error))
  "The colours a word's cell may be given (`states'): their faces.
Faint is the muted colour fainter, as text ░ (nothing at all: a crew
closed, beside its idle hours).")

(defun agent-ui-heatmap--check-states (states)
  "Check a heatmap's STATES, {\"word\": colour}, or fail."
  (unless (and (proper-list-p states) (cl-evenp (length states)))
    (agent-ui--fail "heatmap: states must be an object, {\"word\": colour}, not %s" (agent-ui--show-value states)))
  (cl-loop for (word colour) on states by #'cddr
           do (unless (keywordp word)
                (agent-ui--fail "heatmap: states must be an object, {\"word\": colour}, not %s"
                                (agent-ui--show-value states)))
           (unless (assoc colour agent-ui-heatmap--faces)
             (agent-ui--fail "heatmap: states' %S must be one of %s, not %s"
                             (substring (symbol-name word) 1)
                             (mapconcat #'car agent-ui-heatmap--faces ", ") (agent-ui--show-value colour)))))

(defun agent-ui-heatmap--check-scale (props)
  "Check heatmap PROPS' min and max, and its rows' colours, or fail."
  (let ((min (plist-get props :min)) (max (plist-get props :max))
        (colours (plist-get props :row-colors)))
    (when (and min max (>= min max))
      (agent-ui--fail "heatmap: min (%s) must be under max (%s)" min max))
    (when (> (length colours) (length (plist-get props :rows)))
      (agent-ui--fail "heatmap: row-colors has %d colours, for %d rows"
                      (length colours) (length (plist-get props :rows))))
    (dolist (colour colours)
      (unless (or (null colour) (assoc colour agent-ui-heatmap--faces))
        (agent-ui--fail "heatmap: row-colors' %s must be null or one of %s" (agent-ui--show-value colour)
                        (mapconcat #'car agent-ui-heatmap--faces ", "))))))

(defun agent-ui-heatmap--check (props)
  "Check heatmap PROPS (rows, columns, values, states), or fail; return PROPS."
  (let ((rows (plist-get props :rows)) (columns (plist-get props :columns)) (values (plist-get props :values)))
    (when-let* ((states (plist-get props :states)))
      (agent-ui-heatmap--check-states states))
    (unless (and rows (cl-every #'stringp rows)) (agent-ui--fail "heatmap: rows must be labels"))
    (unless (and columns (cl-every #'stringp columns)) (agent-ui--fail "heatmap: columns must be labels"))
    (agent-ui-heatmap--check-scale props)
    (when-let* ((help (plist-get props :help)))
      (unless (and (= (length help) (length rows))
                   (cl-every (lambda (row) (and (listp row) (<= (length row) (length columns))
                                                (cl-every (lambda (text) (or (null text) (stringp text))) row)))
                             help))
        (agent-ui--fail "heatmap: help must be a row of texts (or nulls) for each row, one for each column")))
    (unless (= (length values) (length rows))
      (agent-ui--fail "heatmap: values has %d rows, for %d row labels" (length values) (length rows)))
    (cl-loop for row in values for i from 1
             do (unless (and (listp row) (= (length row) (length columns)))
                  (agent-ui--fail "heatmap: values' row %d has %s cells, for %d columns"
                                  i (if (listp row) (length row) "no") (length columns)))
             (dolist (cell row)
               (unless (or (null cell) (numberp cell) (stringp cell))
                 (agent-ui--fail "heatmap: values' row %d has %s: a cell is a number, a word or null"
                                 i (agent-ui--show-value cell))))))
  props)

(defun agent-ui-heatmap--range (props)
  "Return the (MIN . MAX) PROPS' numbers are coloured over.
Its min and max, else the lowest and the highest of its values, (0 . 1)
if there's none."
  (let* ((numbers (seq-filter #'numberp (apply #'append (plist-get props :values))))
         (low (or (plist-get props :min) (if numbers (apply #'min numbers) 0)))
         (high (or (plist-get props :max) (if numbers (apply #'max numbers) (1+ low)))))
    (cons low (max low high))))

(defun agent-ui-heatmap--hex (face)
  "Return FACE's foreground as #RRGGBB, a default of its own if it has none."
  (let ((c (face-foreground face nil 'default)))
    (if (and (stringp c) (string-prefix-p "#" c)) c
      (pcase face ('agent-ui-success "#98be65") ('agent-ui-error "#ff6c6b") ('agent-ui-warning "#ecbe7b")
             ('agent-ui-accent "#51afef") ('default "#bbc2cf") (_ "#5b6268")))))

(defun agent-ui-heatmap--background ()
  "The background's colour, #RRGGBB (doom-one's if it has none)."
  (let ((b (face-background 'default nil t)))
    (if (and (stringp b) (string-prefix-p "#" b)) b "#282c34")))

(defun agent-ui-heatmap--mix (a b share)
  "Return the colour SHARE (0 to 1) of the way from colour A to colour B."
  (let ((ra (color-name-to-rgb a)) (rb (color-name-to-rgb b)))
    (if (and ra rb (string-prefix-p "#" a) (string-prefix-p "#" b))
        (apply #'color-rgb-to-hex (append (cl-mapcar (lambda (x y) (+ (* x (- 1 share)) (* y share))) ra rb) '(2)))
      b)))

(defun agent-ui-heatmap--state-face (props word)
  "Return the face of a cell reading WORD, as PROPS' states give it.
Else its state's (passed, failed...), else the accent's.  `faint' for
the muted colour fainter (`agent-ui-heatmap--faces')."
  (or (cl-loop for (key colour) on (plist-get props :states) by #'cddr
               when (string= (downcase (substring (symbol-name key) 1)) (downcase word))
               return (cdr (assoc colour agent-ui-heatmap--faces)))
      (cdr (assoc (downcase word) agent-ui-heatmap--states))
      'agent-ui-accent))

(defun agent-ui-heatmap--share (cell range)
  "Return how far CELL, a number, is in RANGE: 0 (its MIN) to 1 (its MAX).
One past an end (PROPS' min or max given) is at that end."
  (min 1.0 (max 0.0 (/ (- cell (car range)) (float (max 1e-9 (- (cdr range) (car range))))))))

(defun agent-ui-heatmap--row-face (props row)
  "Return the face PROPS' row-colors give its ROWth row's numbers (from 0).
Nil: they're on the scale's colours."
  (cdr (assoc (nth row (plist-get props :row-colors)) agent-ui-heatmap--faces)))

(defun agent-ui-heatmap--color (props cell range &optional least face)
  "Return CELL's colour (#RRGGBB), or nil (empty).
RANGE is the (MIN . MAX) of the numbers, PROPS' scale colours them; on
the blue scale, the lowest LEAST (default 0.15) of the accent's colour on
the background.  FACE: its row's own (`agent-ui-heatmap--row-face'), from
faint to strong in it, whatever the scale."
  (cond
   ((null cell) nil)
   ((stringp cell)
    (let ((face (agent-ui-heatmap--state-face props cell)))
      (if (eq face 'faint)
          (agent-ui-heatmap--mix (agent-ui-heatmap--background) (agent-ui-heatmap--hex 'agent-ui-muted) 0.4)
        (agent-ui-heatmap--hex face))))
   (t
    (let* ((share (agent-ui-heatmap--share cell range))
           (least (or least 0.15))
           (bg (agent-ui-heatmap--background)))
      (pcase (if face 'blue (plist-get props :scale))
        ('green-red (agent-ui-heatmap--mix (agent-ui-heatmap--hex 'agent-ui-success) (agent-ui-heatmap--hex 'agent-ui-error) share))
        ('red-green (agent-ui-heatmap--mix (agent-ui-heatmap--hex 'agent-ui-error) (agent-ui-heatmap--hex 'agent-ui-success) share))
        (_ (agent-ui-heatmap--mix bg (agent-ui-heatmap--hex (if (memq face '(nil faint)) 'agent-ui-accent face)) (+ least (* (- 1 least) share)))))))))

;; AS TEXT, IN A TERMINAL
;; A terminal of 8 or 16 colours shows each colour as the nearest it has:
;; the doom-one hexes fallen back on there (a face's colour is a name:
;; "green") were all its yellow, passed, flaky and failed alike, and a
;; number's shades of blue all one.  As text, a word's cell is in its
;; state's face (the theme's colour for it, in any terminal), and a
;; number's level is its glyph too, ░▒▓█ from the lowest to the highest
;; (its colour fading less: ░ in a faint colour was next to nothing): it
;; reads without colours, in `agent-ui render' too.

(defconst agent-ui-heatmap--shades "░▒▓█"
  "A number's cell as text, by its level: the lowest quarter's first.")

(defun agent-ui-heatmap--shade (share)
  "The glyph of a number SHARE (0 to 1) of the way up its range."
  (aref agent-ui-heatmap--shades (min 3 (floor (* 4 share)))))

(defun agent-ui-heatmap--text-cell (props cell range width &optional row-face)
  "CELL drawn as text, WIDTH columns of its glyph in its face.
A word's state's face, a number's level's glyph and colour (see AS TEXT,
IN A TERMINAL) on PROPS' scale over RANGE, or in ROW-FACE; null, muted
dots."
  (cond
   ((null cell) (propertize (make-string width ?·) 'face 'agent-ui-muted))
   ((stringp cell)
    (let ((face (agent-ui-heatmap--state-face props cell)))
      (if (eq face 'faint)
          (propertize (make-string width ?░) 'face 'agent-ui-muted)
        (propertize (make-string width ?█) 'face face))))
   (t (propertize (make-string width (agent-ui-heatmap--shade (agent-ui-heatmap--share cell range)))
                  'face (list :foreground (agent-ui-heatmap--color props cell range 0.4 row-face))))))

(defun agent-ui-heatmap--legend (props range width &optional text)
  "Return the legend of PROPS: the scale's ends over RANGE, and the words.
Each word used with its colour, packed into lines of WIDTH; an item
\\(a swatch and its word) never split (wrapped as text, a swatch was
left at a line's end, its word on the next).  TEXT: under the text
drawing, its swatches as its cells are (see AS TEXT, IN A TERMINAL)."
  (let* ((values (apply #'append (plist-get props :values)))
         (numbers (seq-filter #'numberp values))
         (words (delete-dups (seq-filter #'stringp values)))
         (span (- (cdr range) (car range)))
         (items (append
                 (when numbers
                   (list (concat (propertize (agent-ui-format-number (car range)) 'face 'agent-ui-muted) " "
                                 (if text
                                     ;; Each level's glyph, once.
                                     (mapconcat (lambda (i) (agent-ui-heatmap--text-cell
                                                             props (+ (car range) (* i (/ span 3.0))) range 1))
                                                '(0 1 2 3) "")
                                   (mapconcat (lambda (i) (propertize "█" 'face (list :foreground (agent-ui-heatmap--color
                                                                                                  props (+ (car range) (* i 0.25 span))
                                                                                                  range))))
                                              '(0 1 2 3 4) ""))
                                 " " (propertize (concat (agent-ui-format-number (cdr range))
                                                         (if-let* ((unit (plist-get props :unit))) (concat " " unit) ""))
                                                 'face 'agent-ui-muted))))
                 (mapcar (lambda (w) (concat (if text
                                                 (agent-ui-heatmap--text-cell props w range 1)
                                               (propertize "█" 'face (list :foreground (agent-ui-heatmap--color props w range))))
                                             " " (propertize w 'face 'agent-ui-muted)))
                         words))))
    (agent-ui-heatmap--pack items width)))

(defun agent-ui-heatmap--pack (items width)
  "ITEMS on lines of WIDTH, two spaces between them, an item never split."
  (let ((lines nil) (line nil))
    (dolist (item items)
      (if (and line (> (+ (string-width line) 2 (string-width item)) width))
          (progn (push line lines) (setq line item))
        (setq line (if line (concat line "  " item) item))))
    (when line (push line lines))
    (mapconcat (lambda (l) (agent-ui-truncate l width)) (nreverse lines) "\n")))

(defun agent-ui-heatmap--heads (columns room)
  "Return COLUMNS' heads, as (HEADS . NUMBERED).
Their labels over their cells, ROOM columns each, if they all fit;
else their numbers, their labels then in a key (`agent-ui-heatmap--key'):
a label cut, its rest was nowhere (\"macos-14-arm6…\"; only labels cut
under 5 columns or read alike were numbered)."
  (if (cl-every (lambda (c) (<= (string-width c) (max 1 room))) columns)
      (cons columns nil)
    (cons (mapcar #'number-to-string (number-sequence 1 (length columns))) t)))

(defun agent-ui-heatmap--key (columns width)
  "Return the COLUMNS' numbers and their labels (\"1 linux  2 macos\").
Packed into lines of WIDTH: under a grid whose labels don't fit
their cells, which are numbered (cut, they all read \"c…\")."
  (agent-ui-heatmap--pack (cl-loop for c in columns for i from 1
                                   collect (concat (propertize (number-to-string i) 'face 'bold) " "
                                                   (propertize c 'face 'agent-ui-muted)))
                          width))

(defun agent-ui-heatmap--latest (props room &optional least)
  "Return PROPS with its latest columns only, as (PROPS . OUT).
Those fitting ROOM columns at LEAST (3) each \(one at least), and OUT how
many earlier ones were left out.  A month of days ran 97 columns
wide at 60."
  (let* ((columns (plist-get props :columns))
         (k (max 1 (min (length columns) (floor room (or least 3)))))
         (out (- (length columns) k)))
    (if (zerop out)
        (cons props 0)
      (cl-flet ((late (rows) (mapcar (lambda (row) (nthcdr out row)) rows)))
        (cons (thread-first (copy-sequence props)
                            (plist-put :columns (nthcdr out columns))
                            (plist-put :values (late (plist-get props :values)))
                            (plist-put :help (late (plist-get props :help))))
              out)))))

(defun agent-ui-heatmap--left-out (out width)
  "The line saying OUT earlier columns were left out, in WIDTH; nil if none."
  (when (> out 0)
    (propertize (agent-ui-truncate (format "… %d earlier %s left out" out (if (= out 1) "column" "columns")) width)
                'face 'agent-ui-muted)))

(defun agent-ui-heatmap--first-rows (props)
  "PROPS with their first `agent-ui-max-rows' rows only."
  (if (<= (length (plist-get props :rows)) agent-ui-max-rows)
      props
    (thread-first (copy-sequence props)
                  (plist-put :rows (seq-take (plist-get props :rows) agent-ui-max-rows))
                  (plist-put :values (seq-take (plist-get props :values) agent-ui-max-rows)))))

(defun agent-ui-heatmap--more-rows (props width)
  "The line saying how many of PROPS' rows aren't drawn, in WIDTH; nil if none."
  (let ((more (- (length (plist-get props :rows)) agent-ui-max-rows)))
    (when (> more 0)
      (propertize (agent-ui-truncate (format "… %d more %s" more (if (= more 1) "row" "rows")) width)
                  'face 'agent-ui-muted))))

(defun agent-ui-heatmap--text (props ctx)
  "Draw heatmap PROPS as text, as CTX says.
Its first `agent-ui-max-rows' rows, the rest said."
  (let* ((more (agent-ui-heatmap--more-rows props (plist-get ctx :width)))
         (props (agent-ui-heatmap--first-rows props))
         (range (agent-ui-heatmap--range props))
         (label-width (min (apply #'max (mapcar #'string-width (plist-get props :rows))) (/ (plist-get ctx :width) 3)))
         ;; The latest columns that fit (a cell 3 columns at least).
         (latest (agent-ui-heatmap--latest props (- (plist-get ctx :width) label-width 1)))
         (props (car latest))
         (rows (plist-get props :rows)) (columns (plist-get props :columns))
         ;; A cell: its block, then a space; its label within the block,
         ;; the cells as wide as the widest label, if there's room (they were
         ;; 6 at most: "macos…" with 72 columns free).
         (cell (max 3 (min (1+ (apply #'max (mapcar #'string-width columns)))
                           (/ (- (plist-get ctx :width) label-width 2) (max 1 (length columns))))))
         (heads (agent-ui-heatmap--heads columns (1- cell))))
    (concat
     (make-string (+ label-width 2) ?\s)
     (string-trim-right (mapconcat (lambda (c) (agent-ui-pad c cell)) (car heads) ""))
     "\n"
     ;; A row's label wrapped in its column, its cells on its first line (it
     ;; was cut with …, its rest nowhere).
     (mapconcat (lambda (row)
                  (pcase-let* ((`(,i ,label . ,cells) row)
                               (face (agent-ui-heatmap--row-face props i))
                               (labels (if (<= (string-width label) label-width)
                                           (list label)
                                         (agent-ui-wrap-lines label (max 1 label-width)))))
                    (concat (agent-ui-pad (car labels) label-width) "  "
                            (mapconcat (lambda (v) (agent-ui-heatmap--text-cell props v range (1- cell) face))
                                       cells " ")
                            (mapconcat (lambda (l) (concat "\n" l)) (cdr labels) ""))))
                (cl-mapcar #'cl-list* (number-sequence 0 (1- (length rows))) rows (plist-get props :values)) "\n")
     (when more (concat "\n" more))
     (when-let* ((note (agent-ui-heatmap--left-out (cdr latest) (plist-get ctx :width))))
       (concat "\n" note))
     (if (cdr heads) (concat "\n" (agent-ui-heatmap--key columns (plist-get ctx :width))) "")
     ;; The legend: the scale's ends, or the words used, fitted to the width.
     "\n"
     (agent-ui-heatmap--legend props range (plist-get ctx :width) t))))

(defun agent-ui-heatmap--gui (props ctx)
  "Draw heatmap PROPS as an image, as CTX says.
Its first `agent-ui-max-rows' rows, the rest said; built a row at a time:
each row's cells in a group of its own (svg.el appends to the end of an
element's children: all the cells in one, the drawing was quadratic)."
  (let* ((more (agent-ui-heatmap--more-rows props (plist-get ctx :width)))
         (props (agent-ui-heatmap--first-rows props))
         (cw (plist-get ctx :char-width)) (lh (plist-get ctx :line-height))
         (range (agent-ui-heatmap--range props))
         (label-w (* cw (+ 2 (min (apply #'max (mapcar #'string-width (plist-get props :rows)))
                                  (/ (plist-get ctx :width) 3)))))
         ;; The latest columns that fit (a cell 3 columns at least).
         (latest (agent-ui-heatmap--latest props (- (plist-get ctx :width) (/ label-w cw))))
         (props (car latest))
         (rows (plist-get props :rows)) (columns (plist-get props :columns))
         ;; Cells 8 columns wide, or as the widest label, if there's room.
         (label (car (seq-sort-by #'string-width #'> (copy-sequence columns))))
         (cell-w (max (* 3 cw) (min (max (* 8 cw) (+ (agent-ui-svg-text-width label (* 0.8 lh)) 6))
                                    (/ (- (* cw (plist-get ctx :width)) label-w) (max 1 (length columns))))))
         ;; Its labels a little smaller if that fits them (0.6 of a line
         ;; at least), else cut or numbered (`agent-ui-heatmap--heads').
         (size (max (* 0.6 lh) (agent-ui-svg-fit-size label (* 0.8 lh) (- cell-w 4))))
         (heads (agent-ui-heatmap--heads columns (floor (+ (/ (- cell-w 4) (* 0.6 size)) 1e-6))))
         (cell-h (round (* 1.5 lh)))
         (top (round (* 1.4 lh)))
         ;; A row's label wrapped in its column (it was cut with …, its rest
         ;; nowhere), its cells a line taller for each more.
         (labels (mapcar (lambda (r)
                           (let ((room (max 1 (- (/ label-w cw) 2))))
                             (if (<= (string-width r) room) (list r) (agent-ui-wrap-lines r room))))
                         rows))
         (heights (mapcar (lambda (l) (+ cell-h (* lh (1- (length l))))) labels))
         (ys (let ((y top)) (mapcar (lambda (h) (prog1 y (setq y (+ y h)))) heights)))
         (svg (svg-create (+ label-w (* cell-w (length columns))) (+ top (apply #'+ heights))))
         (muted (agent-ui-chart--color 'agent-ui-muted)) (fg (agent-ui-chart--color 'default)))
    (cl-loop for c in (car heads) for j from 0
             do (svg-text svg c :x (+ label-w (* j cell-w) (/ cell-w 2)) :y (* 0.9 lh)
                          :font-size (round size) :font-family (agent-ui-svg-font) :font-weight agent-ui-svg-font-weight
                          :fill muted :text-anchor "middle"))
    (svg--append
     svg
     (apply #'dom-node 'g nil
            (cl-loop for row in (plist-get props :values) for label in labels for y in ys for h in heights
                     for i from 0
                     collect
                     (let ((g (dom-node 'g nil))
                           (face (agent-ui-heatmap--row-face props i)))
                       ;; In its column, wrapped (whole on one line, it ran
                       ;; through the cells).
                       (cl-loop for part in label for i from 0
                                do (agent-ui-chart--svg-text g ctx part 0 (+ y (* 0.68 cell-h) (* i lh)) :fill fg))
                       (cl-loop for v in row for j from 0
                                do (let ((color (agent-ui-heatmap--color props v range nil face))
                                         (x (+ label-w (* j cell-w))))
                                     (svg-rectangle g (+ x 1) (+ y 1) (- cell-w 2) (- h 2) :rx 3
                                                    :fill (or color "none") :stroke (if color "none" muted) :stroke-opacity 0.4)
                                     ;; Its number, if it fits the cell (~0.5 of a
                                     ;; line a character): else its colour says it
                                     ;; (numbers overlapped the next cell's).
                                     (when (and v (numberp v)
                                                (<= (* 0.5 lh (string-width (agent-ui-format-number v))) (- cell-w 4)))
                                       (agent-ui-chart--svg-text g ctx (agent-ui-format-number v) (+ x (/ cell-w 2)) (+ y (/ h 2.0) (* 0.18 cell-h))
                                                                 :fill (if (> (agent-ui-heatmap--share v range) 0.55)
                                                                           "#1b1b1b" fg)
                                                                 :text-anchor "middle"))))
                       g))))
    (concat (agent-ui-chart--image svg) "\n"
            (if more (concat more "\n") "")
            (if-let* ((note (agent-ui-heatmap--left-out (cdr latest) (plist-get ctx :width)))) (concat note "\n") "")
            (if (cdr heads) (concat (agent-ui-heatmap--key columns (plist-get ctx :width)) "\n") "")
            ;; The legend, as text: all its lines (only its last was kept).
            (agent-ui-heatmap--legend props range (plist-get ctx :width)))))

;; COMPACT
;; A tile is its characters, as a terminal shows them, the space between two
;; tiles one of them: its hover text and, in the GUI, its image are on them.
;; So the grid lines up by columns, as text does, whatever its labels hold.

(defconst agent-ui-heatmap--widest-tile 4
  "The columns a compact cell takes at most, the space after it one of them.")

(defun agent-ui-heatmap--tile-text (props cell range width &optional face)
  "CELL as a compact heatmap's text, WIDTH columns of its glyph.
As `agent-ui-heatmap--text-cell' (PROPS, RANGE, FACE its row's), but a
faint word's: a dash, ╌, as ░ is a low number's here."
  (if (and (stringp cell) (eq (agent-ui-heatmap--state-face props cell) 'faint))
      (propertize (make-string width ?╌) 'face 'agent-ui-muted)
    (agent-ui-heatmap--text-cell props cell range width face)))

(defun agent-ui-heatmap--tile-image (props cell range width height face)
  "CELL's tile as an image, WIDTH by HEIGHT pixels: a rounded square.
Null: a tile next to the background; a faint word's: a short dash; else
filled with its colour (PROPS, RANGE, FACE its row's)."
  (let ((svg (svg-create width height))
        (bg (agent-ui-heatmap--background))
        (gap (if (< width 12) 1 2)))
    (if (and (stringp cell) (eq (agent-ui-heatmap--state-face props cell) 'faint))
        (let ((long (max 3 (round (* 0.3 width)))))
          (svg-rectangle svg (/ (- width gap long) 2.0) (- (/ height 2.0) 0.75) long 1.5 :rx 0.75
                         :fill (agent-ui-heatmap--mix bg (agent-ui-heatmap--hex 'agent-ui-muted) 0.7)))
      (svg-rectangle svg 0 1 (- width gap) (- height 2) :rx (min 3 (/ width 4.0))
                     :fill (or (agent-ui-heatmap--color props cell range 0.2 face)
                               (agent-ui-heatmap--mix bg (agent-ui-heatmap--hex 'default) 0.06))))
    (agent-ui-svg-image svg)))

(defun agent-ui-heatmap--compact-heads (columns cell)
  "COLUMNS' labels on a line, each from its cell's start, CELL columns each.
One that would run into the one before it left out: \"21\" \"22\" \"23\" at
1 column, \"21\" alone, then the next with room.  Blank ones take none."
  (let ((line ""))
    (cl-loop for label in columns
             for at from 0 by cell
             do (when (and (not (string-blank-p label))
                           (or (string-empty-p line) (< (string-width line) at)))
                  (setq line (concat line (make-string (- at (string-width line)) ?\s) label))))
    (propertize line 'face 'agent-ui-muted)))

(defun agent-ui-heatmap--compact-legend (props range width tile)
  "The legend of compact PROPS over RANGE, in WIDTH: its tiles by TILE.
TILE, a function of a value, gives its tile two columns wide.  The
scale's ends with four tiles between them, then the words used."
  (let* ((values (apply #'append (plist-get props :values)))
         (muted (lambda (text) (propertize text 'face 'agent-ui-muted)))
         (span (- (cdr range) (car range))))
    (agent-ui-heatmap--pack
     (append
      (when (seq-some #'numberp values)
        (list (concat (funcall muted (agent-ui-format-number (car range))) " "
                      (mapconcat (lambda (i) (funcall tile (+ (car range) (* i (/ span 3.0))))) '(0 1 2 3) "")
                      " " (funcall muted (concat (agent-ui-format-number (cdr range))
                                             (if-let* ((unit (plist-get props :unit))) (concat " " unit) ""))))))
      (mapcar (lambda (word) (concat (funcall tile word) " " (funcall muted word)))
              (seq-uniq (seq-filter #'stringp values))))
     width)))

(defun agent-ui-heatmap--compact (props ctx)
  "Draw compact heatmap PROPS, as CTX says: text, its tiles images in the GUI.
Its first `agent-ui-max-rows' rows, the rest said; its latest columns that
fit, a column wide each at least."
  (let* ((width (plist-get ctx :width))
         (gui (agent-ui--gui-p ctx))
         (more (agent-ui-heatmap--more-rows props width))
         (props (agent-ui-heatmap--first-rows props))
         (range (agent-ui-heatmap--range props))
         (label-width (min (apply #'max (mapcar #'string-width (plist-get props :rows))) (max 1 (/ width 2))))
         (room (max 1 (- width label-width 2)))
         (latest (agent-ui-heatmap--latest props room 1))
         (props (car latest))
         (columns (plist-get props :columns))
         (cell (max 1 (min agent-ui-heatmap--widest-tile (/ room (max 1 (length columns))))))
         ;; Each tile's drawing once: most cells are alike.
         (images (make-hash-table :test #'equal))
         (tile (lambda (value face cell)
                 (let ((text (concat (agent-ui-heatmap--tile-text props value range (max 1 (1- cell)) face)
                                     (if (> cell 1) " " ""))))
                   (when gui
                     (let ((image (with-memoization (gethash (list value face cell) images)
                                    (agent-ui-heatmap--tile-image props value range (* cell (plist-get ctx :char-width))
                                                                  (plist-get ctx :line-height) face))))
                       ;; A copy: two neighbours' the same object, Emacs
                       ;; shows them as one.
                       (put-text-property 0 (length text) 'display (copy-sequence image) text)))
                   text))))
    (string-join
     (delq nil
           (append
            (unless (cl-every #'string-blank-p columns)
              (list (concat (make-string (+ label-width 2) ?\s) (agent-ui-heatmap--compact-heads columns cell))))
            (cl-loop
             for label in (plist-get props :rows)
             for values in (plist-get props :values)
             for i from 0
             for face = (agent-ui-heatmap--row-face props i)
             for help = (nth i (plist-get props :help))
             collect
             (concat (agent-ui-pad (agent-ui-truncate label label-width) label-width) "  "
                     (cl-loop
                      for value in values
                      for column in columns
                      for j from 0
                      concat (propertize
                              (funcall tile value face cell)
                              'help-echo (or (nth j help)
                                             (concat (string-trim (substring-no-properties label))
                                                     (if (string-blank-p column) "" (concat " · " column)) ": "
                                                     (cond ((null value) "none")
                                                           ((stringp value) value)
                                                           (t (concat (agent-ui-format-number value)
                                                                      (if-let* ((unit (plist-get props :unit)))
                                                                          (concat " " unit) ""))))))))))
            (list more
                  (agent-ui-heatmap--left-out (cdr latest) width)
                  ;; Under the tiles, not the labels.
                  (let ((legend (agent-ui-heatmap--compact-legend props range room
                                                                  (lambda (value) (funcall tile value nil 2)))))
                    (unless (string-empty-p legend)
                      (let ((indent (make-string (+ label-width 2) ?\s)))
                        (concat indent (string-replace "\n" (concat "\n" indent) legend))))))))
     "\n")))

(defun agent-ui-heatmap--draw-text (props ctx)
  "Draw heatmap PROPS as text, as CTX says, compact or not."
  (if (plist-get props :compact) (agent-ui-heatmap--compact props ctx) (agent-ui-heatmap--text props ctx)))

(defun agent-ui-heatmap--draw-gui (props ctx)
  "Draw heatmap PROPS in the GUI, as CTX says, compact or not."
  (if (plist-get props :compact) (agent-ui-heatmap--compact props ctx) (agent-ui-heatmap--gui props ctx)))

(agent-ui-define heatmap
  "A grid of cells coloured by their values.
ROWS and COLUMNS (labels), VALUES a row of cells for each row: a number,
coloured on a SCALE from the lowest to the highest (\"blue\": low faint,
high strong; \"green-red\": low good, high bad; \"red-green\"), a word
coloured by its state (passed, failed, flaky, skipped...; STATES gives
words colours of their own), or null.  A legend under it; SVG cells with
their values in the GUI.  COMPACT for many cells: small even ones, a line
a row, their values on hover.  A test's results by OS and version, flaky tests
by day, durations by job and branch, agents' hours."
  :props ((rows list "The rows' labels" :required t)
          (columns list "The columns' labels" :required t)
          (values list "A row of cells for each row: numbers, words, nulls" :required t)
          (scale (choice blue green-red red-green) "How numbers are coloured" :default blue)
          (min number "Where the scale starts (default: the lowest value)")
          (max number "Where the scale ends (default: the highest value)")
          (unit string "What the numbers count, in the legend")
          (row-colors list "A colour for each row whose numbers aren't on the scale's, else null: as states' colours")
          (compact boolean "Small even cells, a line a row, nothing in them: their values on hover")
          (help list "Compact: what each cell says on hover, a row of texts (or nulls) for each row")
          (states any "Words' colours, {\"word\": colour}: plain, muted, faint (fainter still), accent, success, warning, error"))
  :example (:title "Test runs by OS"
            :rows ("lexer" "parser" "checker") :columns ("linux" "macos" "windows")
            :values (("passed" "passed" "passed") ("passed" "flaky" "passed") ("failed" "passed" "skipped")))
  :check #'agent-ui-heatmap--check
  :text #'agent-ui-heatmap--draw-text
  :gui #'agent-ui-heatmap--draw-gui)


(provide 'agent-ui-heatmap)

;;; agent-ui-heatmap.el ends here
