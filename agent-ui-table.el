;;; agent-ui-table.el --- The table component  -*- lexical-binding: t; -*-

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

;; Agent UI's table: columns and rows, fitting the width, a cell too long
;; for its column wrapped onto more lines in it.  With a key column, an
;; appended row whose key is there replaces that row: a test's row goes
;; from running to failed.
;;
;;    Test    │ Result │ Error
;;   ─────────┼────────┼─────────────────
;;    lexer   │ passed │
;;    parser  │ failed │ expected ) after
;;            │        │ the arguments
;;
;; Sorted by a column (sort; s on it in the canvas, again the other way), its
;; name marked ↑ or ↓.  Row actions: buttons at each row's end, their prompts
;; filled with its cells ({Test}, {row}).  A cell can be a button too
;; ({"button": "Plan it", "prompt": "Plan {Name}"}): a column of them, headed,
;; in the grid.  Or a list of them, side by side, wrapped onto more lines in
;; a column too narrow, each kept whole.
;;
;;    Name  │ Size │ Plan      │ Do
;;   ───────┼──────┼───────────┼────────────
;;    alpha │ S    │ ⏵ Plan it │ ⏵ Show  ⏵ ✎
;;    beta  │ M    │ ⏵ Plan it │ ⏵ Show  ⏵ ✎

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'agent-ui-core)
(require 'agent-ui-canvas)
(require 'agent-ui-ask)

(defconst agent-ui-table--states
  '(("passed" . agent-ui-success) ("pass" . agent-ui-success) ("ok" . agent-ui-success)
    ("done" . agent-ui-success) ("success" . agent-ui-success) ("succeeded" . agent-ui-success)
    ("✓" . agent-ui-success)
    ("failed" . agent-ui-error) ("fail" . agent-ui-error) ("error" . agent-ui-error)
    ("errored" . agent-ui-error) ("✗" . agent-ui-error)
    ("running" . agent-ui-accent)
    ("pending" . agent-ui-muted) ("skipped" . agent-ui-muted) ("waiting" . agent-ui-muted))
  "Cells reading so (any case) are coloured.")

(defun agent-ui-table--key-index (key columns)
  "Return KEY as an index of COLUMNS.
KEY is a column's index or name, or nil; an error
if there's no such column."
  (cond
   ((null key) nil)
   ((and (integerp key) (<= 0 key) (< key (length columns))) key)
   ((and (stringp key) (cl-position key columns :test #'equal)))
   (t (agent-ui--fail "table: key must be a column, its index (from 0) or name, not %s; columns: %s"
                      (agent-ui--show-value key)
                      (mapconcat (lambda (c) (format "%S" c)) columns ", ")))))

(defun agent-ui-table--check-button (cell row &optional nth)
  "Fail unless CELL, a cell of ROW (its number, from 1), is a button.
A button: {\"button\": its label, \"prompt\": ..., \"submit\": ...,
\"help\": ...}, as an action is (`agent-ui-check-actions'), its label its
button.  NTH: its place in its cell's list of buttons (from 1), named in
the error (\"row 2's button 3's prompt must be text\")."
  (let ((what (if nth (format "row %d's button %d" row nth) (format "row %d's button" row))))
    (cl-loop for (k _) on cell by #'cddr
             unless (memq k '(:button :prompt :submit :help))
             do (agent-ui--fail "table: %s has %s: a button has button (its label), prompt, submit, help"
                                what (agent-ui--show-value (substring (symbol-name k) 1))))
    (dolist (key '(:button :prompt :help))
      (let ((value (plist-get cell key)))
        (unless (or (and (eq key :help) (null value))
                    (and (stringp value) (not (string-blank-p value))))
          (agent-ui--fail "table: %s's %s must be text" what (substring (symbol-name key) 1)))))
    (unless (memq (plist-get cell :submit) '(nil t :false))
      (agent-ui--fail "table: %s's submit is true or false" what))))

(defun agent-ui-table--check-buttons (cell row)
  "Fail unless CELL, a cell of ROW (its number, from 1), is a list of buttons.
Each as `agent-ui-table--check-button' checks it, 6 at most:
\((:button \"Show\" :prompt \"Show {ID}\") (:button \"✎\" :prompt ...))."
  (when (> (length cell) 6)
    (agent-ui--fail "table: row %d has a cell of %d buttons: at most 6" row (length cell)))
  (cl-loop for button in cell
           for nth from 1
           do (unless (and (agent-ui--plist-p button) (plist-member button :button))
                (agent-ui--fail "table: row %d's button %d must be {\"button\": ..., \"prompt\": ...}" row nth))
           (agent-ui-table--check-button button row nth)))

(defun agent-ui-table--buttons-p (value)
  "Non-nil if VALUE, a cell as given, is a list of buttons.
Checked (`agent-ui-table--check-buttons'):
\((:button \"Show\" :prompt \"Show {ID}\") (:button \"✎\" :prompt ...))."
  (and (consp value) (consp (car value))))

(defun agent-ui-table--button (cell)
  "Return the button CELL is, if it's one, else nil.
CELL is its text (`agent-ui-table--cell'); the button as given:
\(:button LABEL :prompt PROMPT :submit SUBMIT :help HELP).  A cell of
several buttons: its first."
  (and (> (length cell) 0) (get-text-property 0 'agent-ui-table-button cell)))

(defun agent-ui-table--buttons (text)
  "Return the buttons on TEXT, a cell's text or a line of it.
Each (START END BUTTON), where it is in TEXT and the button as given:
\"⏵ Show  ⏵ ✎\" gives ((0 6 (:button \"Show\" ...)) (8 11 (:button \"✎\"
...))); text that isn't a button, nil."
  (let ((pos 0) (len (length text)) (runs nil))
    (while (< pos len)
      (let ((next (next-single-property-change pos 'agent-ui-table-button text len)))
        (when-let* ((button (get-text-property pos 'agent-ui-table-button text)))
          (push (list pos next button) runs))
        (setq pos next)))
    (nreverse runs)))

(defun agent-ui-table--widest-button (cell)
  "Return the width of CELL's widest button (a cell of buttons' text).
\"⏵ Show  ⏵ ✎\": 6, a column's narrowest, its buttons wrapped onto
lines under it, each kept whole."
  (cl-loop for (start end) in (agent-ui-table--buttons cell)
           maximize (string-width cell start end)))

(defun agent-ui-table--wrap-buttons (cell width)
  "Return CELL's buttons, side by side, on lines WIDTH wide.
Each button kept whole on a line, as many on one as fit, two spaces
apart: \"⏵ Show  ⏵ ✎  ⏵ ✕\" in 8, (\"⏵ Show\" \"⏵ ✎  ⏵ ✕\").  One wider
than WIDTH wrapped on lines of its own (`agent-ui-wrap-lines'); at most
`agent-ui-max-cell-lines' lines, the last ending with … if there's more."
  (let ((most (max 1 agent-ui-max-cell-lines))
        (lines nil) (line nil))
    (cl-loop for (start end) in (agent-ui-table--buttons cell)
             while (<= (length lines) most)
             do (let ((button (substring cell start end)))
                  (cond ((null line) (setq line button))
                        ((<= (+ (string-width line) 2 (string-width button)) width)
                         (setq line (concat line "  " button)))
                        (t (push line lines)
                           (setq line button)))))
    (when line (push line lines))
    (let ((all (mapcan (lambda (l) (if (> (string-width l) width) (agent-ui-wrap-lines l width) (list l)))
                       (nreverse lines))))
      (when (> (length all) most)
        (setq all (seq-take all most))
        (setcar (last all) (agent-ui-truncate (concat (car (last all)) "…") width)))
      all)))

(defun agent-ui-table--button-props (prompt submit help buffer)
  "Return the text properties making a table's text a button.
Pressed (RET or a click), it puts PROMPT into the session's prompt, or
sends it if SUBMIT; hovered, it says so after its own HELP.  BUFFER is the
one it's drawn for (a canvas holding its buttons' prompts says they're put
into the prompt: `agent-ui-action-help'), not the table's own, where it's
drawn.  A list of (PROPERTY VALUE)."
  (list (list 'agent-ui-action (lambda () (funcall agent-ui-action-function prompt submit)))
        (list 'keymap agent-ui-button-map)
        (list 'mouse-face 'highlight)
        (list 'help-echo (with-current-buffer buffer (agent-ui-action-help prompt submit help)))))

(defun agent-ui-table--check (props)
  "Return PROPS checked and normalized, failing if they are wrong."
  (let* ((columns (plist-get props :columns))
         (n (length columns)))
    (unless (and columns (cl-every #'stringp columns))
      (agent-ui--fail "table: columns must be names: [\"Test\", \"Result\"]"))
    (cl-loop for row in (plist-get props :rows)
             for i from 1
             do (unless (and (listp row) (not (agent-ui--plist-p row)))
                  (agent-ui--fail "table: row %d must be an array of cells, not %s"
                                  i (agent-ui--show-value row)))
             (when (> (length row) n)
               (agent-ui--fail "table: row %d has %d cells, for %d columns" i (length row) n))
             (dolist (cell row)
               (cond ((not (consp cell)))
                     ((and (agent-ui--plist-p cell) (plist-member cell :button))
                      (agent-ui-table--check-button cell i))
                     ((and (proper-list-p cell) (agent-ui--plist-p (car cell)))
                      (agent-ui-table--check-buttons cell i))
                     (t (agent-ui--fail "table: row %d has %s: a cell is text, a number, true, false, null, a button {\"button\": ..., \"prompt\": ...} or a list of buttons"
                                        i (agent-ui--show-value cell))))))
    (let ((align (plist-get props :align)))
      (when (> (length align) n)
        (agent-ui--fail "table: align has %d entries, for %d columns" (length align) n))
      (plist-put props :align
                 ;; By their names (intern-soft took a misspelt one, not yet
                 ;; a symbol, for nil: automatic); null: automatic.
                 (mapcar (lambda (a)
                           (cond ((null a) nil)
                                 ((member a '("left" "right" "center")) (intern a))
                                 ((memq a '(left right center)) a)
                                 (t (agent-ui--fail "table: align is left, right, center or null, not %s"
                                                    (agent-ui--show-value a)))))
                         align)))
    (when (plist-get props :sort)
      (condition-case err
          (agent-ui-table--key-index (plist-get props :sort) columns)
        (agent-ui-error
         (agent-ui--fail "%s" (string-replace "key must be" "sort must be" (agent-ui-error-message err))))))
    (when-let* ((actions (plist-get props :row-actions)))
      (condition-case err
          (agent-ui-check-actions actions t)
        (agent-ui-error (agent-ui--fail "table: row-%s" (agent-ui-error-message err)))))
    (when-let* ((open (plist-get props :row-open)))
      (unless (agent-ui--plist-p open)
        (agent-ui--fail "table: row-open is {\"prompt\": ..., \"submit\": ..., \"help\": ...}"))
      (condition-case err
          (agent-ui-check-actions (list (append (list :label "open") open)) t)
        (agent-ui-error (agent-ui--fail "table: row-open: %s"
                                        (string-replace "action 1's " "its " (agent-ui-error-message err))))))
    (plist-put props :key (agent-ui-table--key-index (plist-get props :key) columns))
    ;; FILL: t (the room spread), a column as its index, or nil (false).
    (when-let* ((fill (plist-get props :fill)))
      (plist-put props :fill
                 (cond ((eq fill :false) nil)
                       ((eq fill t) t)
                       (t (condition-case err
                              (agent-ui-table--key-index fill columns)
                            (agent-ui-error
                             (agent-ui--fail "%s" (string-replace "key must be a column"
                                                                  "fill must be true or a column"
                                                                  (agent-ui-error-message err)))))))))
    ;; Asking the user to pick rows: its settings; what's picked,
    ;; each a row's key cell (or its first; `agent-ui-table--row-answers').
    (when-let* ((select (plist-get props :select)))
      (agent-ui-ask-select-check "table" select)
      ;; Its key cells as they're drawn: a number given for a number's.
      (when (and (plist-get props :selected) (proper-list-p (plist-get props :selected)))
        (setq props (plist-put props :selected (mapcar #'agent-ui-table--cell (plist-get props :selected)))))
      (agent-ui-ask-check "table" (plist-get props :selected) (agent-ui-table--answers props)
                          (eq (plist-get select :multiple) t)))
    props))

(defun agent-ui-table--answer-index (props)
  "Return the column of PROPS a picked row answers with.
Its key, else its first."
  (or (plist-get props :key) 0))

(defun agent-ui-table--row-answers (rows index)
  "Return what each of ROWS answers if picked.
ROWS are their cells as text; its INDEX
cell (its key's, else its first); a row whose cell there another's is too,
its cells (\"parser · failed · 1.2s\", not its buttons), numbered if
they're alike too.  One row picked marks it alone (all those with its key
cell were)."
  (let ((counts (make-hash-table :test #'equal))
        (seen (make-hash-table :test #'equal)))
    (cl-flet ((count (items) (clrhash counts) (dolist (i items) (puthash i (1+ (gethash i counts 0)) counts))))
      (let ((keys (mapcar (lambda (row) (or (nth index row) "")) rows)))
        (count keys)
        (let ((answers (cl-loop for row in rows for key in keys
                                collect (if (= (gethash key counts) 1)
                                            key
                                          (string-join (seq-remove (lambda (cell)
                                                                     (or (string-empty-p cell)
                                                                         (agent-ui-table--button cell)))
                                                                   row)
                                                       " · ")))))
          (count answers)
          (mapcar (lambda (answer)
                    (if (= (gethash answer counts) 1)
                        answer
                      (format "%s (%d)" answer (puthash answer (1+ (gethash answer seen 0)) seen))))
                  answers))))))

(defun agent-ui-table--answers (props)
  "Return each of PROPS' rows' answer, if picked, in order.
See `agent-ui-table--row-answers'."
  (agent-ui-table--row-answers (mapcar (lambda (row) (mapcar #'agent-ui-table--cell row)) (plist-get props :rows))
                               (agent-ui-table--answer-index props)))

(defun agent-ui-table--cell-widths (header rows)
  "Return each column's cells' widths, from HEADER's and ROWS'.
Their cells' widths, measured once: a list per column, its header's first."
  (apply #'cl-mapcar #'list header rows))

(defconst agent-ui-table--longest-state
  (apply #'max (mapcar (lambda (s) (length (car s))) agent-ui-table--states))
  "The longest cell coloured by its state: longer ones aren't looked up.")

(defun agent-ui-table--narrowest (width)
  "Return the narrowest a column is made in a table WIDTH columns wide.
8, less
when narrow (6 at 24), 3 at least.  Narrower, every cell read a few
characters a line (\"doo\", \"m-h\"): columns are left out instead (said
under it)."
  (max 3 (min 8 (/ width 4))))

(defun agent-ui-table--narrowests (columns key max-width &optional buttons)
  "Return each of COLUMNS' narrowest in MAX-WIDTH.
COLUMNS are their cells' widths (`--cell-widths'): its widest cell's, at most
`agent-ui-table--narrowest'; KEY's (the
column naming a row) whole, up to MAX-WIDTH.  BUTTONS: each column's widest
button (a list, or nil: none), kept whole too, not wrapped (\"⏵ Plan\" over
\"it\")."
  (let ((narrowest (agent-ui-table--narrowest max-width)))
    (cl-loop for cells in columns
             for i from 0
             for button = (or (nth i buttons) 0)
             collect (min (apply #'max cells)
                          (if (eql i key) max-width (min max-width (max narrowest button)))))))

(defun agent-ui-table--widths (columns max-width &optional narrowests)
  "Return each column's width (COLUMNS: their cells' widths).
See `--cell-widths'.  Its
widest cell's, the widest cut down until the table fits MAX-WIDTH, none
under its NARROWESTS' (`--narrowests'), else under 3."
  (let* ((widths (vconcat (mapcar (lambda (cells) (apply #'max cells)) columns)))
         (n (length widths))
         ;; A table's width: each column and a space either side, a │ between,
         ;; less the last one's trailing space.
         (over (- (+ (cl-reduce #'+ widths) (* 3 n) -2) max-width)))
    (when (> over 0)
      ;; Down to their own narrowests first, then to 3.
      (agent-ui-table--cut widths (make-vector n 3)
                           (agent-ui-table--cut widths
                                                (vconcat (mapcar (lambda (f) (max 3 f))
                                                                 (or narrowests (make-list n 3))))
                                                over)))
    (append widths nil)))

(defun agent-ui-table--cut (widths floors over)
  "Cut OVER columns off WIDTHS (a vector, changed), none under its FLOORS'.
The widest first, the leftmost of those as wide, as cutting a column at a
time would, but a level at a time: the widest down to the next widest's
width (or their highest floor) at once.  A column at a time, a cell of
megabytes took a million turns.  Return what's left of OVER: what the
floors kept."
  (let ((n (length widths)) (done nil))
    (while (and (> over 0) (not done))
      (let ((top nil) (tied nil))
        ;; The widest above its floor, and those as wide, left to right.
        (dotimes (i n)
          (let ((w (aref widths i)))
            (when (> w (aref floors i))
              (cond ((or (null top) (> w top)) (setq top w tied (list i)))
                    ((= w top) (push i tied))))))
        (if (null top)
            (setq done t)
          (setq tied (nreverse tied))
          ;; The level they go down to: the next widest's above its floor,
          ;; or the highest of their own floors.
          (let ((next (apply #'max (mapcar (lambda (i) (aref floors i)) tied)))
                (k (length tied)))
            (dotimes (i n)
              (let ((w (aref widths i)))
                (when (and (< w top) (> w (aref floors i)) (> w next))
                  (setq next w))))
            (if (>= over (* k (- top next)))
                (progn (dolist (i tied) (aset widths i next))
                       (setq over (- over (* k (- top next)))))
              ;; Partway: each as much, the leftmost ones one more.
              (let ((each (/ over k)) (more (% over k)))
                (cl-loop for i in tied
                         for j from 0
                         do (aset widths i (- top each (if (< j more) 1 0))))
                (setq over 0)))))))
    over))

(defun agent-ui-table--fitting (narrowests max-width)
  "How many columns fit MAX-WIDTH, each at its NARROWESTS' (`--narrowests'):
those on the left, one at least."
  (let ((k (length narrowests)))
    (while (and (> k 1)
                (> (+ (apply #'+ (seq-take narrowests k)) (* 3 k) -2) max-width))
      (cl-decf k))
    k))

(defun agent-ui-table--fit (cell-widths key room buttons)
  "Return how many columns fit ROOM and their widths, as (SHOWN . WIDTHS).
CELL-WIDTHS are their cells' widths (`--cell-widths'); KEY and BUTTONS as
`--narrowests' takes them."
  (let* ((narrowests (agent-ui-table--narrowests cell-widths key room buttons))
         (shown (agent-ui-table--fitting narrowests room)))
    (cons shown (agent-ui-table--widths (seq-take cell-widths shown) room (seq-take narrowests shown)))))

(defun agent-ui-table--filled (widths fill room)
  "Return WIDTHS (the columns shown) widened to fill ROOM, as FILL says.
FILL nil: as they are; t: the room left spread over them, the leftmost
ones a column more; a column's index: that one widened (the last shown,
if it's left out).  Columns 8, 5 and 4 wide take 24 of a room of 30
\(a space either side of each, a │ between): t, 10, 7 and 6; 0, 14, 5
and 4."
  (let ((left (- room (+ (apply #'+ widths) (* 3 (length widths)) -2)))
        (n (length widths)))
    (cond ((or (null fill) (<= left 0)) widths)
          ((eq fill t) (cl-loop for w in widths
                                for i from 0
                                collect (+ w (/ left n) (if (< i (% left n)) 1 0))))
          (t (let ((at (min fill (1- n))))
               (cl-loop for w in widths
                        for i from 0
                        collect (if (= i at) (+ w left) w)))))))

(defun agent-ui-table--height (measured widths)
  "Return about how many lines rows take in columns WIDTHS wide.
MEASURED are each row's cells' widths: a cell wider than its column is
its width over the column's lines, `agent-ui-max-cell-lines' at most.
Broken at spaces, it may take a line more: an estimate, to compare two
layouts by."
  (let ((most (max 1 agent-ui-max-cell-lines)))
    (cl-loop for row in measured
             sum (cl-loop for w in row
                          for width in widths
                          maximize (min most (max 1 (ceiling w (max 1 width))))))))

(defun agent-ui-table--number (cell)
  "Return CELL as a number, if it's one.
With a unit or % maybe (\"0.4s\": 0.4,
\"1,204\": 1204, \"12 MB\": 12), or nil (\"2026-11-14\", \"12:01:03\",
\"1.2.10\": their leading numbers alone sorted them wrong)."
  (when (string-match "\\`[-+]?[0-9][0-9,]*\\(?:\\.[0-9]+\\)?\\(?: ?\\(?:%\\|[[:alpha:]][[:alpha:]/]*\\)\\)?\\'"
                      (string-trim cell))
    (string-to-number (string-replace "," "" (string-trim cell)))))

(defun agent-ui-table--right-p (cell)
  "Non-nil if CELL is a number, aligned right.
Digits, a sign, a decimal
point, thousands' commas, % maybe; not a version or a date (\"1.2.10\",
\"2026-11-14\": they were, as numbers)."
  (string-match-p "\\`[-+]?\\(?:[0-9][0-9,]*\\(?:\\.[0-9]*\\)?\\|\\.[0-9]+\\)%?\\'" cell))

(defconst agent-ui-table--units '(("ms" . 0.001) ("s" . 1) ("min" . 60) ("m" . 60) ("h" . 3600) ("d" . 86400))
  "A duration's units, in seconds.")

(defun agent-ui-table--duration (cell)
  "Return CELL as a duration in seconds, or nil if it isn't one.
Examples are \"2m 05s\", \"850ms\", \"1.2s\", \"1h\":
numbers each with a unit, nothing else."
  (let ((rest (string-trim cell)) (seconds 0) (case-fold-search nil))
    (while (and rest (not (string-empty-p rest)))
      (if (string-match "\\`\\([0-9]+\\(?:\\.[0-9]+\\)?\\) ?\\(ms\\|min\\|[smhd]\\)\\b *" rest)
          (setq seconds (+ seconds (* (string-to-number (match-string 1 rest))
                                      (cdr (assoc (match-string 2 rest) agent-ui-table--units))))
                rest (substring rest (match-end 0)))
        (setq rest nil seconds nil)))
    (and (not (string-empty-p (string-trim cell))) seconds)))

(defun agent-ui-table--sorted (rows column descending)
  "Return ROWS (their cells as text) sorted by COLUMN's cells.
As durations if they all are
\(\"2m 05s\", \"850ms\"), else as numbers if they all are (a unit or % after
them maybe), else as text, the numbers in it by their value (dates, times,
versions: 1.2.9 before 1.2.10); DESCENDING the other way; empty cells last."
  (let* ((cells (seq-remove #'string-empty-p (mapcar (lambda (r) (nth column r)) rows)))
         (durations (and cells (cl-every #'agent-ui-table--duration cells)))
         (numbers (and cells (cl-every #'agent-ui-table--number cells)))
         (before (lambda (a b)
                   (cond (durations (< (agent-ui-table--duration a) (agent-ui-table--duration b)))
                         (numbers (< (agent-ui-table--number a) (agent-ui-table--number b)))
                         (t (string-version-lessp (downcase a) (downcase b)))))))
    (cl-stable-sort (copy-sequence rows)
                    (lambda (ra rb)
                      (let ((a (nth column ra)) (b (nth column rb)))
                        (cond ((string-empty-p a) nil)
                              ((string-empty-p b) t)
                              (descending (funcall before b a))
                              (t (funcall before a b))))))))

(defun agent-ui-table--fill (prompt columns row)
  "Return PROMPT with {COLUMN} as ROW's cell in that column.
A column by its name (of COLUMNS),
else its index: {0}; {row} as all of them (not its buttons; a button's
own, its label; a cell of several, their labels: \"Show, ✎\")."
  (cl-flet ((text (cell) (if (agent-ui-table--button cell)
                             (mapconcat (lambda (run) (plist-get (nth 2 run) :button))
                                        (agent-ui-table--buttons cell) ", ")
                           cell)))
    (replace-regexp-in-string
     "{\\([^{}]+\\)}"
     (lambda (match)
       (let ((name (match-string 1 match)))
         (cond
          ((equal name "row")
           (mapconcat #'identity
                      (cl-loop for c in columns for cell in row
                               unless (agent-ui-table--button cell)
                               collect (if (string-empty-p c) cell (format "%s: %s" c cell)))
                      ", "))
          ((cl-position name columns :test #'equal) (text (nth (cl-position name columns :test #'equal) row)))
          ((and (string-match-p "\\`[0-9]+\\'" name) (< (string-to-number name) (length row)))
           (text (nth (string-to-number name) row)))
          (t match))))
     prompt t t)))

(defun agent-ui-table--row-buttons (actions columns row)
  "Return ACTIONS as buttons for ROW.
Their prompts filled with its cells (COLUMNS name them)."
  (mapconcat
   (lambda (action)
     (let ((prompt (agent-ui-table--fill (plist-get action :prompt) columns row))
           (submit (eq (plist-get action :submit) t)))
       (agent-ui-button (agent-ui-button-label (plist-get action :label))
                        (lambda () (funcall agent-ui-action-function prompt submit))
                        (format "RET: %s \"%s\"" (if submit "send" "put into the prompt")
                                (truncate-string-to-width prompt 60 nil nil "…")))))
   actions "  "))

(defun agent-ui-table--cell (value &optional still)
  "Return VALUE as a cell's text, on one line.
A line break shown as ⏎, a tab as a
space (they broke the table's lines and its border).  Most have neither: as
they are (a copy for each, a table's drawing was most of its time in
collecting garbage).  A button ({\"button\": \"Plan it\", \"prompt\": ...}):
\"⏵ Plan it\" (`agent-ui-button-label': its icon not underlined), the
button on it (`agent-ui-table--button'); STILL (a still picture's, where
it does nothing): \"Plan it\".  A list of buttons: theirs,
two spaces apart, each its own on it (`agent-ui-table--buttons'):
\"⏵ Show  ⏵ ✎\"."
  (cond
   ((agent-ui-table--buttons-p value)
    (mapconcat (lambda (button) (agent-ui-table--cell button still)) value "  "))
   ((and (consp value) (plist-get value :button))
    (let ((label (agent-ui-table--cell (plist-get value :button))))
      (propertize (if still label (agent-ui-button-label label)) 'agent-ui-table-button value)))
   (t (let ((text (agent-ui-cell value)))
        (if (not (string-match-p "[\t\n\r]" text))
            text
          (replace-regexp-in-string
           "\t" " " (replace-regexp-in-string "\r?\n" "⏎" text)))))))

(defun agent-ui-table--wrap (cell width)
  "Return CELL, wider than WIDTH, as its lines in a column WIDTH wide.
Each is (TEXT
. ITS-WIDTH): broken at spaces (`agent-ui-wrap'), at most
`agent-ui-max-cell-lines' of them, the last ending with … if there's more.
Only its start is wrapped, enough for those lines: a cell of megabytes as
quickly as a sentence.  A cell of several buttons: each kept whole
\(`agent-ui-table--wrap-buttons')."
  (mapcar (lambda (line) (cons line (string-width line)))
          (if (and (agent-ui-table--button cell) (cdr (agent-ui-table--buttons cell)))
              (agent-ui-table--wrap-buttons cell width)
            (agent-ui-wrap-lines cell width))))

(defvar agent-ui-table--layouts (make-hash-table :test #'eq :weakness 'key)
  "The layouts tables were drawn in, by their rows.
See `agent-ui-table--layout-key'; by their
rows (the list): an append draws only its rows if the layout stays.")

(defun agent-ui-table--layout (props ctx)
  "Return how PROPS' table is laid out in CTX.
A plist of its parts (its cells as
text, the rows drawn and their cells' widths, its header, columns shown,
widths, alignments, buttons beside or under)."
  (let* ((columns (plist-get props :columns))
         (n (length columns))
         ;; A still picture's buttons (a snapshot's): their labels alone.
         (still (plist-get ctx :still))
         (convert (lambda (row)
                    (let ((cells (mapcar (lambda (value) (agent-ui-table--cell value still)) row)))
                      (append cells (make-list (- n (length cells)) "")))))
         (total (length (plist-get props :rows)))
         (sort (agent-ui-table--key-index (plist-get props :sort) columns))
         (descending (eq (plist-get props :descending) t))
         ;; Asking: every row's cells (each row's answer depends on the
         ;; others').  Else, more rows than drawn: only those drawn
         ;; converted, sorted by their sort column's cells alone (all
         ;; converted, thousands of rows took most of each drawing).
         (converted (when (or (plist-get props :select) (<= total agent-ui-max-rows))
                      (mapcar convert (plist-get props :rows))))
         (rows (cond (converted (seq-take (if sort (agent-ui-table--sorted converted sort descending) converted)
                                          agent-ui-max-rows))
                     ;; Each row as (its sort cell . the row), sorted by its first.
                     (sort (mapcar (lambda (pair) (funcall convert (cdr pair)))
                                   (seq-take (agent-ui-table--sorted
                                              (mapcar (lambda (row)
                                                        (cons (agent-ui-table--cell (nth sort row)) row))
                                                      (plist-get props :rows))
                                              0 descending)
                                             agent-ui-max-rows)))
                     (t (mapcar convert (seq-take (plist-get props :rows) agent-ui-max-rows)))))
         ;; The sorted column's name marked.
         (header (cl-loop for c in columns for i from 0
                          collect (if (eql i sort) (concat c (if descending " ↓" " ↑")) c)))
         ;; Its rows' buttons: not in a still picture (a snapshot).
         (actions (and (not (plist-get ctx :still)) (plist-get props :row-actions)))
         (actions-width (if actions
                            (+ 2 (apply #'+ (mapcar (lambda (a) (+ 3 (string-width (agent-ui-button-icon))
                                                                   (string-width (plist-get a :label))))
                                                    actions)))
                          0))
         ;; Each cell measured once.
         (measured (mapcar (lambda (row) (mapcar #'string-width row)) rows))
         (cell-widths (agent-ui-table--cell-widths (mapcar #'string-width header) measured))
         ;; Each column's widest button, kept whole (nil: there's none); a
         ;; cell of several, its widest (the others wrapped under it).
         (buttons (let ((widest (make-vector n 0)) (any nil))
                    (cl-loop for row in rows
                             do (cl-loop for cell in row
                                         for i from 0
                                         when (agent-ui-table--button cell)
                                         do (setq any t)
                                         (aset widest i (max (agent-ui-table--widest-button cell)
                                                             (aref widest i)))))
                    (and any (append widest nil))))
         ;; The columns that fit, each at its narrowest (the key column
         ;; whole, the others 8 wide, less when narrow): the others left
         ;; out, said under it (squeezed to 3, every cell a few characters
         ;; a line).  Its rows' buttons on lines of their own: the whole
         ;; width the columns'.
         (key (agent-ui-table--answer-index props))
         (alone (agent-ui-table--fit cell-widths key (max 4 (plist-get ctx :width)) buttons))
         ;; Beside: their room taken from the columns.
         (with (and actions (agent-ui-table--fit cell-widths key (max 4 (- (plist-get ctx :width) actions-width))
                                                 buttons)))
         ;; Buttons beside the cells, on each row's first line, unless that
         ;; leaves a column out or makes the table longer than a line of
         ;; them under each row would (a column squeezed, its cells many
         ;; more lines).  Wrapped cells don't put them under: they did
         ;; whenever a cell wrapped at all, a sentence in a pane, most tables.
         (beside (and with
                      (= (car with) (car alone))
                      (or (eq (plist-get props :nowrap) t)
                          (<= (agent-ui-table--height measured (cdr with))
                              (+ (agent-ui-table--height measured (cdr alone)) (length rows))))))
         (shown (car (if beside with alone)))
         ;; FILL: as wide as the room the columns were fitted in, a border
         ;; around it (a panel's) reached.
         (widths (agent-ui-table--filled (cdr (if beside with alone)) (plist-get props :fill)
                                         (max 4 (- (plist-get ctx :width) (if beside actions-width 0)))))
         (align (cl-loop for i below n
                         collect (or (nth i (plist-get props :align))
                                     ;; Numbers to the right.
                                     (let ((cells (seq-remove #'string-empty-p
                                                              (mapcar (lambda (r) (nth i r)) rows))))
                                       (if (and cells (cl-every #'agent-ui-table--right-p cells))
                                           'right
                                         'left))))))
    (list :columns columns :n n :total total :rows rows :measured measured :header header
          :actions actions :beside beside :shown shown :widths widths :align align
          ;; Asking: each row's answer, by the row (sorted, it's the same
          ;; list); the rows pickable (not once answered, nor in a still
          ;; picture).
          :answer-of (when (plist-get props :select)
                       (let ((answers (make-hash-table :test #'eq)))
                         (cl-mapc (lambda (row answer) (puthash row answer answers))
                                  converted (agent-ui-table--row-answers converted (agent-ui-table--answer-index props)))
                         answers))
          :props props :select (plist-get props :select)
          :pick (and (plist-get props :select) (not (plist-get props :answered)) (not (plist-get ctx :still))))))

(defun agent-ui-table--layout-key (layout ctx)
  "Return what of LAYOUT its drawn lines depend on, given CTX.
An append keeps them if it's
the same: the width, the header, the columns shown, their widths and
alignments, the buttons."
  (list (plist-get ctx :width) (plist-get layout :header) (plist-get layout :shown)
        (plist-get layout :widths) (plist-get layout :align)
        (and (plist-get layout :actions) t) (plist-get layout :beside)))

(defun agent-ui-table--left-out (layout ctx)
  "Return the line saying which columns LAYOUT leaves out.
Nil: none; wrapped to
CTX's width under its start: each named (cut, the last ones weren't)."
  (let ((n (plist-get layout :n))
        (shown (plist-get layout :shown)))
    (when (< shown n)
      (propertize
       (concat " " (replace-regexp-in-string
                    "\n" "\n   " (agent-ui-wrap (format "… %d more %s: %s" (- n shown)
                                                       (if (= (- n shown) 1) "column" "columns")
                                                       (string-join (nthcdr shown (plist-get layout :columns)) ", "))
                                               (- (plist-get ctx :width) 3))))
       'face 'agent-ui-muted))))

(defun agent-ui-table--build (layout ctx rows measured &optional full)
  "Return ROWS' lines laid out as LAYOUT says, within CTX.
MEASURED are their cells' widths.  FULL:
the whole table, its header, \"no rows yet\" and what's left out too."
  (let ((columns (plist-get layout :columns))
        (total (plist-get layout :total))
        (header (plist-get layout :header))
        (actions (plist-get layout :actions))
        (beside (plist-get layout :beside))
        (widths (plist-get layout :widths))
        (align (plist-get layout :align))
        ;; Asking (select): a mark before each row, the row a button picking it.
        (select (plist-get layout :select))
        (props (plist-get layout :props))
        ;; NOWRAP: a cell too wide cut, …, not wrapped: a row a line.
        (nowrap (eq (plist-get (plist-get layout :props) :nowrap) t))
        ;; The buffer it's drawn for (its canvas), its buttons' hover text
        ;; its own (`agent-ui-table--button-props').
        (origin (current-buffer)))
    ;; Its text made plain in a buffer, where its cells' faces and columns go
    ;; noted, then put on the string taken out once: each made once (joined
    ;; as strings, every cell's properties were copied at each join; put in
    ;; the buffer, they were made twice: most of the drawing went in
    ;; collecting that garbage).  The same hidden buffer each time (made and
    ;; killed each time, it cost as much again), no change hooks.
    (let ((marks nil) (text nil))
      (with-current-buffer (get-buffer-create " *agent-ui-table*")
        (setq-local buffer-undo-list t)
        (let ((inhibit-modification-hooks t))
          (erase-buffer)
          (cl-flet ((line (cells &optional face trim measured after)
                      ;; Each cell its column's (`s' there sorts by it), one too
                      ;; wide for it wrapped there: the row as many lines as its
                      ;; tallest cell's, the others blank under theirs, a line
                      ;; after the first under its start (asking: under its
                      ;; mark).  MEASURED its cells' widths (else measured here);
                      ;; TRIM: each line's trailing spaces left out, its marks
                      ;; cut there.  AFTER (its buttons): at its first line's
                      ;; end, after the last column; where, (START . END), its
                      ;; value (else nil).
                      (let* ((after-at nil)
                             (cell-widths (or measured (mapcar #'string-width cells)))
                             ;; Its cells too wide, as their lines; the others
                             ;; nil.  Most rows have none: nil, a line.
                             (pieces (and (cl-loop for w in cell-widths for width in widths
                                                   thereis (> w width))
                                          (cl-loop for cell in cells for w in cell-widths for width in widths
                                                   collect (and (> w width)
                                                                (if nowrap
                                                                    (let ((cut (truncate-string-to-width cell width nil nil "…")))
                                                                      (list (cons cut (string-width cut))))
                                                                  (agent-ui-table--wrap cell width))))))
                             (height (if pieces (apply #'max (mapcar #'length pieces)) 1)))
                        (dotimes (k height)
                          (unless (= k 0)
                            (insert "\n" (if select "    " "")))
                          (let ((start (point)))
                            (cl-loop for cell in cells
                                     for cell-width in cell-widths
                                     for tail = pieces then (cdr tail)
                                     for width in widths
                                     for a in align
                                     for i from 0
                                     do (let* ((lines (car tail))
                                               (piece (and lines (nth k lines)))
                                               (text (cond (lines (or (car piece) "")) ((= k 0) cell) (t "")))
                                               (space (max 0 (- width (cond (lines (or (cdr piece) 0))
                                                                            ((= k 0) cell-width)
                                                                            (t 0)))))
                                               (left (pcase a ('right space) ('center (/ space 2)) (_ 0)))
                                               ;; A button: its label, the button over it
                                               ;; (over the row's too, a row-open's).
                                               (button (agent-ui-table--button cell))
                                               ;; Its colour by its whole text.
                                               (state (and (not button)
                                                           (<= (length cell) agent-ui-table--longest-state)
                                                           (cdr (assoc-string cell agent-ui-table--states t)))))
                                          (unless (= i 0)
                                            (push (list (point) (1+ (point)) 'face 'agent-ui-muted) marks)
                                            (insert "│"))
                                          (let ((from (point)))
                                            (insert " " (make-string left ?\s)
                                                    (if button (substring-no-properties text) text)
                                                    (make-string (- space left) ?\s) " ")
                                            (push (list from (point) 'agent-ui-table-column i) marks)
                                            (cond
                                             ((string-empty-p text))
                                             ;; In a still picture, its label alone: text.
                                             ((and button (plist-get ctx :still)))
                                             (button
                                              ;; Each button on this line (a cell of
                                              ;; several, side by side) its own: its
                                              ;; text alone, not the space around it.
                                              (cl-loop
                                               for (run-start run-end each) in (agent-ui-table--buttons text)
                                               do (let ((start (+ from 1 left run-start))
                                                        (end (+ from 1 left run-end)))
                                                    ;; Its faces, as on its text: its
                                                    ;; icon's (not underlined), its label's.
                                                    (let ((pos run-start))
                                                      (while (< pos run-end)
                                                        (let ((next (next-single-property-change
                                                                     pos 'face text run-end)))
                                                          (push (list (+ from 1 left pos) (+ from 1 left next)
                                                                      'face (get-text-property pos 'face text))
                                                                marks)
                                                          (setq pos next))))
                                                    (dolist (prop (agent-ui-table--button-props
                                                                   (agent-ui-table--fill (plist-get each :prompt) columns cells)
                                                                   (eq (plist-get each :submit) t)
                                                                   (plist-get each :help)
                                                                   origin))
                                                      (push (list start end (car prop) (cadr prop)) marks)))))
                                             ((or face state)
                                              (push (list (1+ from) (1- (point)) 'face (or face state)) marks))))))
                            (when (and after (= k 0))
                              (let ((from (point)))
                                (insert " " after)
                                (setq after-at (cons from (point)))))
                            (when trim
                              (let ((end (point)))
                                (skip-chars-backward " \t\n\r" start)
                                (delete-region (point) end))
                              ;; This line's marks (the latest) cut at its end.
                              (let ((cut (point)) (kept nil))
                                (while (and marks (>= (caar marks) start))
                                  (let ((m (pop marks)))
                                    (cond ((>= (car m) cut))
                                          ((> (cadr m) cut) (push (list (car m) cut (nth 2 m) (nth 3 m)) kept))
                                          (t (push m kept)))))
                                (setq marks (nconc (nreverse kept) marks))))))
                        after-at)))
            ;; No column named: no header, the rows alone.
            (when (and full (not (cl-every #'string-empty-p columns)))
              (when select (insert "    "))
              (line header 'bold t)
              (insert "\n" (if select "    " "")
                      ;; As wide as the lines: the last column's has no space after it.
                      (propertize (mapconcat (lambda (w) (make-string (+ w 2) ?─))
                                             (append (butlast widths) (list (1- (car (last widths)))))
                                             "┼")
                                  'face 'agent-ui-muted)
                      "\n"))
            (if rows
                (cl-loop for row in rows
                         for row-widths in measured
                         for first = t then nil
                         do (unless first (insert "\n"))
                         (let* ((row-start (point))
                                (answer (and select (gethash row (plist-get layout :answer-of))))
                                (multiple (and select (eq (plist-get select :multiple) t)))
                                ;; The row (its mark and cells, not its buttons) a
                                ;; button picking it, while it can be.  BUTTONS:
                                ;; where they are in it, (START . END), beside.
                                (pickable (lambda (&optional buttons)
                                            (let ((parts (cl-remove-if-not
                                                          (lambda (part) (< (car part) (cdr part)))
                                                          (if buttons
                                                              (list (cons row-start (car buttons))
                                                                    (cons (cdr buttons) (point)))
                                                            (list (cons row-start (point))))))
                                                  (props-of
                                                   (if-let* ((open (and (not (plist-get layout :pick))
                                                                        (not (plist-get ctx :still))
                                                                        (plist-get props :row-open))))
                                                       ;; ROW-OPEN: the row itself a button.
                                                       (agent-ui-table--button-props
                                                        (agent-ui-table--fill (plist-get open :prompt) columns row)
                                                        (eq (plist-get open :submit) t)
                                                        (plist-get open :help)
                                                        origin)
                                                     (when (plist-get layout :pick)
                                                       (let ((toggled (agent-ui-ask-toggled props answer multiple)))
                                                         (list (list 'agent-ui-action
                                                                     (lambda () (agent-ui-ask-change
                                                                                 ctx (list :selected toggled))))
                                                               (list 'keymap agent-ui-button-map)
                                                               (list 'mouse-face 'highlight)
                                                               (list 'help-echo (if multiple "RET: (un)check it"
                                                                                  "RET: choose it"))))))))
                                              (dolist (part parts)
                                                (dolist (prop props-of)
                                                  (push (list (car part) (cdr part) (car prop) (cadr prop)) marks)))))))
                           (when select
                             (insert (agent-ui-ask-mark (agent-ui-ask-picked-p props answer) multiple) " "))
                           (cond
                            ;; Its buttons on its first line, after the last column.
                            (beside (funcall pickable
                                             (line row nil nil row-widths
                                                   (agent-ui-table--row-buttons actions columns row))))
                            (actions (line row nil t row-widths)
                                     (funcall pickable)
                                     (insert "\n " (agent-ui-truncate (agent-ui-table--row-buttons actions columns row)
                                                                      (1- (plist-get ctx :width)))))
                            (t (line row nil t row-widths)
                               (funcall pickable)))))
              (insert " " (propertize "no rows yet" 'face 'agent-ui-muted)))
            (when (and full (> total (length rows)))
              (insert "\n " (propertize (format "… %d rows more" (- total (length rows)))
                                        'face 'agent-ui-muted)))
            (when-let* ((left-out (and full (agent-ui-table--left-out layout ctx))))
              (insert "\n" left-out))
            (setq text (buffer-string))
            (erase-buffer))))
      ;; Its cells' and bars' properties, on the string itself.
      (dolist (m marks)
        (put-text-property (1- (nth 0 m)) (1- (nth 1 m)) (nth 2 m) (nth 3 m) text))
      text)))


(defun agent-ui-table--text (props ctx)
  "Return PROPS' table as text, laid out within CTX's width."
  (let* ((select (plist-get props :select))
         (width (plist-get ctx :width))
         ;; Asking: a mark's 4 columns before each row.
         (inner (if select (plist-put (copy-sequence ctx) :width (max 10 (- width 4))) ctx))
         (layout (agent-ui-table--layout props inner)))
    ;; Its layout kept, by its rows: an append draws only its rows if it
    ;; stays (`agent-ui-table--extend').
    (puthash (plist-get props :rows) (agent-ui-table--layout-key layout inner) agent-ui-table--layouts)
    (let ((table (agent-ui-table--build layout inner (plist-get layout :rows) (plist-get layout :measured) t)))
      (if (not select)
          table
        (agent-ui-ask-around props ctx table (agent-ui-table--answers props))))))

(defun agent-ui-table--extend (old new ctx)
  "Return OLD's drawing edited into NEW's, or nil to draw it again.
NEW is OLD with rows appended, within CTX: the new rows' lines put after
the others
\(before what's
left out), if the layout stays (no column wider, nor aligned otherwise, the
buttons where they were), nothing sorts them, and all are drawn."
  (let ((old-rows (plist-get old :rows))
        (new-rows (plist-get new :rows)))
    (when (and old-rows
               ;; Asking: drawn again (its marks and buttons).
               (not (plist-get new :select))
               (> (length new-rows) (length old-rows))
               (<= (length new-rows) agent-ui-max-rows)
               (not (plist-get new :sort))
               (equal (agent-ui--plist-delete old :rows) (agent-ui--plist-delete new :rows))
               (cl-every #'equal old-rows new-rows))
      (let* ((before (gethash old-rows agent-ui-table--layouts))
             (layout (agent-ui-table--layout new ctx))
             (key (agent-ui-table--layout-key layout ctx)))
        (when (equal before key)
          (puthash new-rows key agent-ui-table--layouts)
          (let ((added (- (length new-rows) (length old-rows))))
            (list (list 'insert (let ((left-out (agent-ui-table--left-out layout ctx)))
                                  (if left-out (1+ (cl-count ?\n left-out)) 0))
                        (agent-ui-table--build layout ctx (last (plist-get layout :rows) added)
                                               (last (plist-get layout :measured) added))))))))))

;; ====== SORTING IN THE CANVAS ======


(defun agent-ui-table-sort ()
  "Sort the table at point by the column at point; again, the other way.
Kept as its sort and descending (the agent sees it)."
  (interactive)
  (let ((column (get-text-property (point) 'agent-ui-table-column)))
    (unless column
      (user-error "No table's column here"))
    (let* ((id (agent-ui--component-at-point))
           (component (agent-ui-get id :canvas (current-buffer)))
           (columns (plist-get component :columns))
           (current (ignore-error agent-ui-error (agent-ui-table--key-index (plist-get component :sort) columns)))
           (descending (and (eql current column) (not (eq (plist-get component :descending) t))))
           (name (nth column columns)))
      (agent-ui-update id (list :sort (if (and (not (string-empty-p name))
                                               (= (cl-count name columns :test #'equal) 1))
                                          name
                                        column)
                                :descending (and descending t))
                       :canvas (current-buffer))
      (message "Sorted by %s, %s" (if (string-empty-p name) (format "column %d" (1+ column)) name)
               (if descending "descending" "ascending")))))


(defun agent-ui-table--append (component patch)
  "Return COMPONENT with PATCH's rows.
With a key column, a row whose key is there
replaces that row; the others after.  The rows the user picked (select)
still picked, as they answer now (a first cell another row now has too:
its cells)."
  (cl-loop for (k _) on patch by #'cddr
           unless (memq k '(:id :rows))
           do (agent-ui--fail "table: only rows can be appended to"))
  (let* ((key (agent-ui-table--key-index (plist-get component :key) (plist-get component :columns)))
         (old-rows (plist-get component :rows))
         (rows (copy-sequence old-rows))
         (selected (plist-get component :selected))
         ;; Each key's first row, by its place in the list (its cons): each
         ;; row's key read once (looked up in all the rows for each row
         ;; appended, a batch into thousands took seconds).
         (places (and key (make-hash-table :test #'equal)))
         (added nil) (tail nil))
    (when key
      (cl-loop for place on rows
               when (listp (car place))
               do (let ((k (agent-ui-cell (nth key (car place)))))
                    (unless (gethash k places) (puthash k place places)))))
    (dolist (row (plist-get patch :rows))
      (let* ((k (and key (listp row) (agent-ui-cell (nth key row))))
             (place (and k (gethash k places))))
        (if place
            (setcar place row)
          ;; After the others, all added at once.
          (let ((new (list row)))
            (if tail (setcdr tail new) (setq added new))
            (setq tail new)
            (when k (puthash k new places))))))
    (setq rows (nconc rows added))
    (let ((component (plist-put (copy-sequence component) :rows rows)))
      (if (not (and selected (proper-list-p selected)))
          component
        ;; Rows keep their places (replaced in place, or added after).
        (let* ((answers (lambda (rows) (agent-ui-table--answers (list :rows rows :key (or key 0)))))
               (before (funcall answers old-rows))
               (now (funcall answers rows))
               (picked (delq nil (mapcar (lambda (answer) (cl-position (agent-ui-table--cell answer) before
                                                                      :test #'equal))
                                         selected))))
          (plist-put component :selected (mapcar (lambda (i) (nth i now)) picked)))))))

(agent-ui-define table
  "A table: COLUMNS (their names) and ROWS, fitting the width.
ROWS are arrays of cells: text, numbers, true, false, null; a cell too long
for its column is wrapped onto more lines in it; cells reading passed,
failed, running, pending... are coloured.  With KEY (a column's index or
name), appending a row whose key is there replaces that row: append
{\"rows\": [[\"parser\", \"failed\", \"1.2s\"]]}.  SORT orders its rows by a
column (DESCENDING the other way); ROW-ACTIONS are buttons on each row
putting a prompt with its cells into the session's prompt; ROW-OPEN makes
the row itself one (a commit's line opening it); a cell can be one too,
{\"button\": \"Plan it\", \"prompt\": \"Plan {Name}\"}: a column of buttons,
under its header; or a list of them, side by side in their column (a row's
Show, Comment, Dismiss).  SELECT asks the user to pick rows (which to
fix): marks before them, Send puts \"Answer to ID (QUESTION): their keys\"
into your prompt.  FILL makes it as wide as its width (a panel's border
reached): true spreads the room over its columns, a column takes it all."
  :props ((columns list "The columns' names (all \"\": no header, the rows alone)" :required t)
          (rows list "The rows, each an array of cells: text, a number, true, false, null, a button {\"button\": its label, \"prompt\", \"submit\", \"help\"}, the prompt's {Column} its row's cell, or a list of buttons (6 at most), side by side in their column")
          (key any "The column (index from 0, or name) whose cell identifies a row")
          (align list "Each column's alignment: left, right, center (numbers: right)")
          (sort any "The column (index from 0, or name) its rows are sorted by (s on a column in the canvas)")
          (descending boolean "Sorted the other way: largest first")
          (row-actions list "Buttons on each row: [{\"label\", \"prompt\", \"submit\"}], the prompt's {Column} its cell, {row} all")
          (nowrap boolean "Each row a line: a cell too wide cut, …, not wrapped")
          (fill any "As wide as its width, a panel's border reached: true spreads the room left over its columns; a column (index from 0, or name) takes it all")
          (row-open any "The row itself a button (RET or a click on it): {\"prompt\", \"submit\", \"help\"}, the prompt's {Column} (or {0}, by its index) its cell")
          (select any "Ask the user to pick rows: {\"question\", \"multiple\", \"note\"} (its answer sent at once); the answer names their KEY cells (else the first; a row whose cell another's is too, by its cells)")
          (selected list "The rows picked so far (their key cells): a default, or the user's")
          (note-text string "The user's note")
          (answered string "The answer given (then it can't be changed)"))
  :example (:title "Tests" :columns ("Test" "Result" "Time") :key 0
            :rows (("lexer" "passed" "0.4s") ("parser" "running" nil)))
  :check #'agent-ui-table--check
  :append #'agent-ui-table--append
  :extend #'agent-ui-table--extend
  :text #'agent-ui-table--text)


(provide 'agent-ui-table)

;;; agent-ui-table.el ends here
