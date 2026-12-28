;;; agent-ui-heatmap-tests.el --- Tests for Agent UI: the heatmap component  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-heatmap.el: the heatmap component, drawn as text at a width and in the
;; GUI, checked (what's wrong said), changed; its example right.

;;; Code:

(require 'agent-ui-components-test-helper)

(ert-deftest agent-ui-components/heatmap-gui-numbers-fit-their-cells ()
  "In the GUI a cell's number is shown only if it fits the cell (\"130.25\"
overlapped the next cell's, \"1234\" spilled out of the last)."
  (let ((svg (agent-ui-test-aue-svg (list :type "heatmap" :rows '("build" "test")
                                  :columns (mapcar (lambda (i) (format "c%d" i)) (number-sequence 1 12))
                                  :values (list (list 12.5 130.25 14 1 2 3 4 5 6 7 22 1234)
                                                (number-sequence 1 12)))
                            50)))
    ;; Cells of 28 px: two digits fit, five and four don't.
    (should (string-match-p ">12</text>" svg))
    (should-not (string-match-p ">130.25</text>" svg))
    (should-not (string-match-p ">1234</text>" svg))))

(ert-deftest agent-ui-components/heatmap-legend-whole ()
  "A legend wider than the width: on more lines, each swatch with its word
(\"█\" was left at a line's end, \"skipped\" alone on the next), and all of
its lines in the GUI too (only the last was kept)."
  (let* ((component '(:type "heatmap" :rows ("lexer" "parser" "checker") :columns ("linux" "macos" "windows")
                    :values (("passed" "passed" "passed") ("passed" "flaky" "passed") ("failed" "passed" "skipped"))))
         (text (agent-ui-test-aue-draw component :width 30))
         ;; Its last lines (above them, the columns' key: "windows" doesn't
         ;; fit its cell, so they're numbered).
         (legend (last (split-string text "\n") 2)))
    (should (equal legend '("█ passed  █ flaky  █ failed" "█ skipped")))
    (let ((gui (substring-no-properties
                (agent-ui-render component (agent-ui-context :width 30 :graphic t :char-width 8 :line-height 16)))))
      (should (string-match-p "█ passed  █ flaky  █ failed\n█ skipped\\'" gui)))))

(ert-deftest agent-ui-components/heatmap-latest-columns-that-fit ()
  "More columns than fit (a month of days): the latest that fit, the earlier
ones said left out, text and GUI (it ran 97 columns wide at 60, the SVG 784
px in 480)."
  (let* ((days (mapcar (lambda (i) (format "d%d" i)) (number-sequence 1 30)))
         (component (list :type "heatmap" :rows '("lexer" "parser") :columns days
                        :values (list (make-list 30 "passed") (append (make-list 29 "passed") '("failed")))))
         (text (agent-ui-test-aue-draw component :width 60)))
    (dolist (line (split-string text "\n"))
      (should (<= (string-width line) 60)))
    (should (string-match-p "… 13 earlier columns left out" text))
    ;; The latest kept: the last day's failure among them (the legend says
    ;; the states shown).
    (should (string-match-p "█ failed" text))
    (let ((svg (agent-ui-test-aue-svg component 60)))
      (string-match "<svg width=\"\\([0-9]+\\)\"" svg)
      (should (<= (string-to-number (match-string 1 svg)) 480)))
    (should (string-match-p "earlier columns left out\n.*█ failed"
                            (substring-no-properties
                             (agent-ui-render component (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16)))))
    ;; Few columns: all of them, no note.
    (should-not (string-match-p "left out" (agent-ui-test-aue-draw '(:type "heatmap" :rows ("a") :columns ("x" "y") :values (("passed" "failed"))))))))

(ert-deftest agent-ui-components/heatmap-column-labels-whole ()
  "Column labels whole when the width allows, the cells widened for them
\(cut to 6: \"macos…\" with 72 columns free); else cut, or numbered with
a key under the grid when cut they'd read under 5 columns or alike (every
one \"c…\" at 20), text and GUI."
  (let ((component '(:type "heatmap" :rows ("lexer" "parser") :columns ("linux" "macos-long-name" "windows")
                   :values (("passed" "failed" "passed") ("passed" "flaky" "passed")))))
    (should (string-prefix-p "        linux           macos-long-name windows\n"
                             (agent-ui-test-aue-draw component :width 60)))
    (let ((text (agent-ui-test-aue-draw component :width 24)))
      (should (string-prefix-p "        1    2    3\n" text))
      (should (string-search "\n1 linux\n2 macos-long-name\n3 windows\n" text))
      (dolist (line (split-string text "\n"))
        (should (<= (string-width line) 24))))
    ;; The GUI: whole with room, numbered and keyed in a narrow pane.
    (let ((svg (agent-ui-test-aue-svg component 100)))
      (should (string-match-p ">macos-long-name</text>" svg)))
    (let* ((text (agent-ui-render component (agent-ui-context :width 20 :graphic t :char-width 8 :line-height 16)))
           (svg (plist-get (cdr (get-text-property 0 'display text)) :data)))
      (should (string-match-p ">1</text>.*>2</text>.*>3</text>" svg))
      (should-not (string-match-p "&#8230;</text>" (car (split-string svg ">lexer<"))))
      (should (string-search "\n1 linux\n2 macos-long-name\n3 windows\n" (substring-no-properties text))))))

(ert-deftest agent-ui-components/heatmap-gui-row-labels-cut ()
  "In the GUI a long row label is wrapped in its column, its cells taller
(whole on one line it ran through the cells; cut, its rest was nowhere:
doom-cbj)."
  (let ((svg (agent-ui-test-aue-svg '(:type "heatmap" :rows ("test_parser_handles_unicode_identifiers" "lexer")
                              :columns ("linux" "macos" "windows")
                              :values (("passed" "failed" "passed") ("passed" "passed" "flaky")))
                            40)))
    (should-not (string-match-p "&#8230;" svg))
    (should (string-match-p ">test_parser_h</text>.*>andles_unicod</text>.*>e_identifiers</text>" svg))
    ;; Its cells as tall as its three lines; the next row's one.
    (should (string-match-p "<rect width=\"[0-9.]+\" height=\"54\"" svg))
    (should (string-match-p "<rect width=\"[0-9.]+\" height=\"22\"" svg))))

(ert-deftest agent-ui-components/heatmap-numbers ()
  (let ((component '(:type "heatmap" :rows ("a" "b") :columns ("mon" "tue") :values ((1 5) (nil 9)))))
    ;; Each number's level its glyph too (it reads without colours), the
    ;; legend each level's once.
    (should (equal (agent-ui-test-aue-draw component)
                   "   mon tue\na  ░░░ ▓▓▓\nb  ··· ███\n1 ░▒▓█ 9"))
    ;; Coloured on the scale: the lowest faint, the highest strong.
    (let* ((text (agent-ui-render component (agent-ui-context :width 60)))
           (colour (lambda (n) (plist-get (get-text-property (+ (string-search "\na  " text) 4 (* n 4)) 'face text) :foreground))))
      (should (stringp (funcall colour 0)))
      (should-not (equal (funcall colour 0) (funcall colour 1))))
    ;; green-red: low good, high bad.
    (let ((text (agent-ui-render (plist-put (copy-sequence component) :scale "green-red") (agent-ui-context))))
      (should (stringp (plist-get (get-text-property (+ (string-search "\na  " text) 4) 'face text) :foreground))))))

(ert-deftest agent-ui-components/heatmap-text-in-a-terminal-of-few-colours ()
  "As text, a word's cell is in its state's face, its legend's swatch too:
in a terminal of 8 colours a face's colour is a name (\"green\"), and the
doom-one hexes fallen back on were all that terminal's yellow, passed,
flaky and failed alike.  A number's level is its glyph, ░▒▓█, whatever the
colours."
  (let* ((component '(:type "heatmap" :rows ("a") :columns ("x" "y" "z" "w" "v")
                      :values (("passed" "flaky" "failed" "skipped" "queued"))))
         (text (agent-ui-render component (agent-ui-context :width 60)))
         (row (+ (string-search "\na  " text) 4))
         (face-at (lambda (n) (get-text-property (+ row (* n 3)) 'face text))))
    (should (equal (mapcar face-at '(0 1 2 3 4))
                   '(agent-ui-success agent-ui-warning agent-ui-error agent-ui-muted agent-ui-accent)))
    ;; The legend's swatches: the same faces.
    (let ((legend (string-search "█ passed" text)))
      (should (eq (get-text-property legend 'face text) 'agent-ui-success))))
  ;; Numbers: the lowest quarter ░, then ▒, ▓, the highest █.
  (should (string-search "a  ░░ ▒▒ ▓▓ ██\n"
                         (agent-ui-test-aue-draw '(:type "heatmap" :rows ("a") :columns ("w" "x" "y" "z")
                                                   :values ((0 30 60 100)))))))

(ert-deftest agent-ui-components/heatmap-states ()
  (let ((text (agent-ui-test-aue-draw '(:type "heatmap" :rows ("lexer") :columns ("linux" "macos") :values (("passed" "failed"))))))
    (should (equal text "       linux macos\nlexer  █████ █████\n█ passed  █ failed")))
  ;; In the GUI: SVG cells, a number's value in it; the legend as text.
  (let* ((text (agent-ui-render '(:type "heatmap" :rows ("a") :columns ("x" "y") :values ((3 7)))
                                (agent-ui-context :width 40 :graphic t)))
         (svg (plist-get (cdr (get-text-property 0 'display text)) :data)))
    (should (= 2 (cl-count ?\n (replace-regexp-in-string "<rect" "\n" svg))))
    (should (string-match-p ">7</text>" svg))
    (should (string-suffix-p "3 █████ 7" (substring-no-properties text)))))

(ert-deftest agent-ui-components/heatmap-many-rows-capped-built-linearly ()
  "A heatmap of more rows than drawn (`agent-ui-max-rows'): the first drawn,
the rest said; its SVG built a row at a time (each element appended to one
with few children: appended to a long list each, it took 35 s for 1000
rows) (doom-ht6.139)."
  (let* ((agent-ui-max-rows 50)
         (columns (mapcar (lambda (i) (format "d%d" i)) (number-sequence 1 10)))
         (component (list :type "heatmap" :columns columns
                          :rows (mapcar (lambda (i) (format "test-%d" i)) (number-sequence 1 120))
                          :values (make-list 120 (make-list 10 3))))
         (text (agent-ui-test-aue-draw component)))
    (should (string-search "test-50 " text))
    (should-not (string-search "test-51 " text))
    (should (string-search "70 more rows" text))
    (let ((most 0))
      (cl-letf* ((append-fn (symbol-function 'dom-append-child))
                 ((symbol-function 'dom-append-child)
                  (lambda (node child)
                    (setq most (max most (length (dom-children node))))
                    (funcall append-fn node child))))
        (let ((drawn (agent-ui-render component (agent-ui-context :width 120 :graphic t :char-width 8 :line-height 16))))
          (should (string-search "70 more rows" drawn))))
      ;; A row's cells and labels, the columns' heads: never all the cells.
      (should (< most 40)))))

(ert-deftest agent-ui-components/heatmap-states-of-its-own ()
  "Words given colours of their own (`states'): an agent's hours working,
waiting on you, idle, closed.  As text each its face (faint: ░ in the
muted one), the legend's swatches the same; a word not given keeps its
state's or the accent; in the GUI faint the muted colour on the
background, not the muted one idle has."
  (let* ((component '(:type "heatmap" :rows ("ada") :columns ("09" "10" "11" "12" "13" "14")
                      :values (("working" "waiting on you" "idle" "closed" "passed" "queued"))
                      :states (:working "success" :waiting\ on\ you "warning" :idle "muted" :closed "faint"
                               :passed "error")))
         (text (agent-ui-render component (agent-ui-context :width 60)))
         (row (+ (string-search "\nada  " text) 6))
         (face-at (lambda (n) (get-text-property (+ row (* n 3)) 'face text))))
    (should (equal (mapcar face-at '(0 1 2 3 4 5))
                   '(agent-ui-success agent-ui-warning agent-ui-muted agent-ui-muted agent-ui-error agent-ui-accent)))
    (should (string-search "ada  ██ ██ ██ ░░ ██ ██\n" (substring-no-properties text)))
    (should (string-search "█ working  █ waiting on you  █ idle  ░ closed" (substring-no-properties text)))
    (should (eq (get-text-property (string-search "░ closed" text) 'face text) 'agent-ui-muted))
    ;; The GUI: idle filled with the muted colour, closed fainter.
    (let ((fills (let ((svg (agent-ui-test-aue-svg component 60)) (start 0) fills)
                   (while (string-match "<rect [^>]*fill=\"\\(#[0-9a-f]+\\)\"" svg start)
                     (push (match-string 1 svg) fills)
                     (setq start (match-end 0)))
                   (nreverse fills))))
      (should (equal (nth 2 fills) (agent-ui-heatmap--hex 'agent-ui-muted)))
      (should-not (member (nth 3 fills) (list (nth 2 fills) (agent-ui-heatmap--background)))))))

;; ====== COMPACT ======

(defconst agent-ui-test-heatmap--hours
  '(:type "heatmap" :compact t :rows ("builder" "you") :columns ("21" "" "" "00")
    :values ((0.5 nil 2 "closed") (nil 1 nil "closed")) :min 0 :max 2 :unit "at work"
    :row-colors (nil "warning") :states (:closed "faint")
    :help (("half of one" nil "ada, ken" nil) nil))
  "A compact heatmap: hours by role, one of them in a colour of its own.")

(ert-deftest agent-ui-components/heatmap-compact ()
  "Compact: a line a row, its tiles as wide as fit (4 columns at most, the
space after each one of them), a blank label none; an empty cell dots, a
faint word dashes (░ is a low number's); the scale's ends as given, with
its unit; a row in its own colour."
  (should (equal (agent-ui-test-aue-draw agent-ui-test-heatmap--hours :width 60)
                 (concat "         21          00\n"
                         "builder  ▒▒▒ ··· ███ ╌╌╌ \n"
                         "you      ··· ▓▓▓ ··· ╌╌╌ \n"
                         "         0 ░ ▒ ▓ █  2 at work  ╌  closed")))
  ;; A row's own colour: another than the scale's for the same number.
  (let* ((text (agent-ui-render (plist-put (copy-sequence agent-ui-test-heatmap--hours) :values '((1 1 1 1) (1 1 1 1)))
                                (agent-ui-context :width 60)))
         (at (lambda (row) (get-text-property (+ (string-search row text) 9) 'face text))))
    (should-not (equal (funcall at "builder") (funcall at "you      ")))))

(ert-deftest agent-ui-components/heatmap-compact-says-on-hover ()
  "What a tile says on hover: its help, else its row, column and value."
  (let* ((text (agent-ui-render agent-ui-test-heatmap--hours (agent-ui-context :width 60)))
         (says (lambda (row n) (get-text-property (+ (string-search row text) 9 (* 4 n)) 'help-echo text))))
    (should (equal (mapcar (lambda (n) (funcall says "builder" n)) '(0 1 2 3))
                   '("half of one" "builder: none" "ada, ken" "builder · 00: closed")))
    (should (equal (funcall says "you      " 1) "you: 1 at work"))))

(ert-deftest agent-ui-components/heatmap-compact-narrow ()
  "Narrow: tiles a column wide, side by side, no line wider than there's
room; a label that would run into another left out; narrower still, the
latest columns."
  (let* ((hours (mapcar (lambda (h) (format "%02d" h)) (number-sequence 0 23)))
         (component (list :type "heatmap" :compact t :rows '("builder") :columns hours
                          :values (list (number-sequence 1 24))
                          :help (list (mapcar (lambda (h) (concat "at " h)) hours))))
         (lines (split-string (agent-ui-test-aue-draw component :width 34) "\n")))
    (should (equal (car lines) "         00 03 06 09 12 15 18 21"))
    (should (= (string-width (nth 1 lines)) 33))
    (let* ((text (agent-ui-render component (agent-ui-context :width 27)))
           (lines (split-string text "\n")))
      (dolist (line lines)
        (should (<= (string-width line) 27)))
      (should (string-search "… 6 earlier columns" text))
      ;; The hover text left out with its column.
      (should (equal (get-text-property 9 'help-echo (nth 1 lines)) "at 06")))))

(ert-deftest agent-ui-components/heatmap-compact-gui ()
  "In the GUI each tile is an image as wide as its characters, a line high,
the row's label the text it was, with its faces; two alike side by side
two objects (Emacs shows one object's as one image); an empty cell and a
faint word drawn, each its way."
  (let* ((component (thread-first (copy-sequence agent-ui-test-heatmap--hours)
                                  (plist-put :rows (list (propertize "builder" 'face 'bold) "you"))
                                  (plist-put :values '((2 2 nil "closed") (nil nil nil nil)))))
         (text (agent-ui-render component (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16)))
         (row (string-search "builder" text))
         (image (lambda (n) (get-text-property (+ row 9 (* 4 n)) 'display text)))
         (svg (lambda (n) (plist-get (cdr (funcall image n)) :data))))
    (should (eq (get-text-property row 'face text) 'bold))
    (should-not (get-text-property row 'display text))
    (should (string-match-p "<svg width=\"32\" height=\"16\"" (funcall svg 0)))
    (should (equal (funcall image 0) (funcall image 1)))
    (should-not (eq (funcall image 0) (funcall image 1)))
    (should (= (length (seq-uniq (mapcar svg '(0 1 2 3)))) 3))))

(ert-deftest agent-ui-components/heatmap-scale-ends ()
  "MIN and MAX: the scale's ends whatever the values, one past them at them."
  (should (string-search "a  ░ ▒ █ █\n0 ░▒▓█ 4"
                         (replace-regexp-in-string
                          "\\([░▒▓█]\\)\\1+" "\\1"
                          (agent-ui-test-aue-draw '(:type "heatmap" :rows ("a") :columns ("w" "x" "y" "z")
                                                    :values ((0.5 1 4 9)) :min 0 :max 4))
                          nil nil nil))))

(ert-deftest agent-ui-components/heatmap-wrong ()
  (should (string-match-p "min (3) must be under max (2)"
                          (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values ((1)) :min 3 :max 2))))
  (should (string-match-p "row-colors' \"pink\" must be null or one of"
                          (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values ((1))
                                                     :row-colors ("pink")))))
  (should (string-match-p "row-colors has 2 colours, for 1 rows"
                          (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values ((1))
                                                     :row-colors (nil nil)))))
  (should (string-match-p "help must be a row of texts"
                          (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values ((1))
                                                     :help ((3))))))
  (should (string-match-p "states' \"closed\" must be one of plain, muted, faint, accent, success, warning, error, not \"grey\""
                          (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values (("closed"))
                                                     :states (:closed "grey")))))
  (should (string-match-p "states must be an object"
                          (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values (("closed"))
                                                     :states ("closed" "faint")))))
  (should (string-match-p "values has 1 rows, for 2" (agent-ui-test-aue-error '(:type "heatmap" :rows ("a" "b") :columns ("x") :values ((1))))))
  (should (string-match-p "row 1 has 2 cells, for 1" (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values ((1 2))))))
  (should (string-match-p "a cell is a number, a word or null" (agent-ui-test-aue-error '(:type "heatmap" :rows ("a") :columns ("x") :values (((1)))))))
  (should (string-match-p "rows must be labels" (agent-ui-test-aue-error '(:type "heatmap" :rows (1) :columns ("x") :values ((1)))))))

;;; agent-ui-heatmap-tests.el ends here
