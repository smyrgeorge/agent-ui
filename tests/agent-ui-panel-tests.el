;;; agent-ui-panel-tests.el --- Tests for Agent UI: the panel component  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-panel.el: the panel component, drawn as text at a width and in the
;; GUI, checked (what's wrong said), changed; its example right.

;;; Code:

(require 'agent-ui-components-test-helper)

;; doom-1ck
(ert-deftest agent-ui-components/panel-image-sizes-whatever-their-scale ()
  "An image's size in a panel, whatever its :scale: an image component's
create-image puts :scale default in it (a symbol), which failed the whole
panel (\"⚠ Wrong type argument: number-or-marker-p, default\"); a file's
size, from image-size, counts its scale already (a number scaled it twice);
an SVG's data size is scaled by a number."
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
            ((symbol-function 'imagep) #'always)
            ((symbol-function 'image-size) (lambda (&rest _) '(552.4 . 135))))
    (should (equal (agent-ui-panel--image-size '(image :type png :file "x.png" :scale default)) '(552 . 135)))
    (should (equal (agent-ui-panel--image-size '(image :type png :file "x.png" :scale 2)) '(552 . 135)))
    (should (equal (agent-ui-panel--image-size '(image :type svg :data "<svg width=\"40\" height=\"16\"/>" :scale default))
                   '(552 . 135))))
  (should (equal (agent-ui-panel--image-size '(image :type svg :data "<svg width=\"40\" height=\"16\"/>" :scale 2))
                 '(80 . 32)))
  ;; Not in a graphic frame: an SVG's own size, a file's unknown.
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) nil)))
    (should (equal (agent-ui-panel--image-size '(image :type svg :data "<svg width=\"40\" height=\"16\"/>" :scale default))
                   '(40 . 16)))
    (should-not (agent-ui-panel--image-size '(image :type png :file "x.png" :scale default))))
  ;; An image component in a panel, as the canvas has it: drawn, no error.
  (let* ((file (expand-file-name "tests/fixtures/image.png" agent-ui-test-root))
         (text (cl-letf (((symbol-function 'image-size) (lambda (&rest _) '(300 . 200))))
                 (agent-ui-render (list :type "panel" :layout "column"
                                        :children (list (list :type "image" :id "a" :file file)
                                                        (list :type "text" :id "b" :text "under it")))
                                  (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16)))))
    (should-not (string-search "⚠" (substring-no-properties text)))
    (should (string-search "under it" (substring-no-properties text)))))

(ert-deftest agent-ui-components/panel-a-column-its-dividers ()
  "A column's children one under another, a blank line between; with
dividers, a muted line across instead (in its border, as wide as its
inside); false, as none."
  (let* ((component (lambda (&rest more)
                      (append (list :type "panel" :layout "column"
                                    :children '((:type "text" :id "a" :text "first")
                                                (:type "text" :id "b" :text "second")))
                              more)))
         (lines (lambda (component) (split-string (substring-no-properties
                                                   (agent-ui-render component (agent-ui-context :width 20)))
                                                  "\n"))))
    (should (equal (funcall lines (funcall component :border :false)) '("first" "" "second")))
    (should (equal (funcall lines (funcall component :border :false :dividers :false)) '("first" "" "second")))
    (should (equal (funcall lines (funcall component :border :false :dividers t))
                   (list "first" (make-string 20 ?─) "second")))
    (let* ((text (agent-ui-render (funcall component :dividers t) (agent-ui-context :width 20)))
           ;; The divider's line, the third (not the top border's ─).
           (divider (nth 2 (split-string text "\n"))))
      (should (equal (substring-no-properties divider) (concat "│ " (make-string 16 ?─) " │")))
      (should (eq (get-text-property (string-search "──" divider) 'face divider) 'agent-ui-muted)))))

(ert-deftest agent-ui-components/panel-past-the-cap-its-frame-whole ()
  "A panel past `agent-ui-max-chars' (doom-coj): each child cut, inside the
frame, the children after it shown, the bottom border kept."
  (let* ((agent-ui-max-chars 2000)
         (row (make-string 60 ?a))
         (component `(:type "panel" :id "cap"
                    :children ((:type "table" :id "big" :columns ("Row" "Text")
                                      :rows ,(mapcar (lambda (i) (list (format "row %d" i) row)) (number-sequence 1 180)))
                               (:type "text" :id "after" :text "The text after the table"))))
         (lines (split-string (agent-ui-test-aue-draw component) "\n")))
    (should (string-prefix-p "╭" (car lines)))
    (should (string-prefix-p "╰" (car (last lines))))
    ;; Each line inside the frame (no note outside it).
    (dolist (line (butlast (cdr lines)))
      (should (string-prefix-p "│" line))
      (should (string-suffix-p "│" line)))
    ;; The table's own cut, inside it; the child after it shown.
    (should (seq-some (lambda (line) (string-match-p "│ … [0-9]+ characters more +│" line)) lines))
    (should (seq-some (lambda (line) (string-search "The text after the table" line)) lines))))

(ert-deftest agent-ui-components/panel-its-own-limit ()
  "A panel's lines past `agent-ui-panel-max-chars': cut, a line inside its
frame saying how many more, its bottom border kept; nested ones too."
  (let* ((agent-ui-panel-max-chars 600)
         (child (lambda (id) `(:type "text" :id ,id :text ,(mapconcat (lambda (i) (format "line %d" i))
                                                                       (number-sequence 1 30) "\n"))))
         (component `(:type "panel" :id "outer"
                    :children (,(funcall child "a")
                               (:type "panel" :id "inner" :children (,(funcall child "b") ,(funcall child "c"))))))
         (text (agent-ui-test-aue-draw component))
         (lines (split-string text "\n")))
    ;; Its lines' characters within the limit (its frame's sides added):
    ;; not the 90 lines' 5,000 of them.
    (should (< (length text) (* 2 600)))
    (should (string-prefix-p "╰" (car (last lines))))
    (should (string-match-p "│ … [0-9]+ lines more +│" (car (last lines 2))))
    (should (= (length (car (last lines 2))) (length (car lines))))))

(ert-deftest agent-ui-components/panel-row-and-column ()
  (let ((row '(:type "panel" :layout "row" :min-width 8
               :children ((:type "text" :title "A" :text "one") (:type "text" :title "B" :text "two\nlines")))))
    (should (equal (agent-ui-test-aue-draw row :width 30)
                   (concat "╭────────────────────────────╮\n"
                           "│ A           │ B            │\n"
                           "│ one         │ two          │\n"
                           "│             │ lines        │\n"
                           "╰────────────────────────────╯")))
    ;; Weights: shares of the width.
    (should (string-prefix-p "╭────────────────────────────╮\n│ A       │ B"
                             (agent-ui-test-aue-draw (plist-put (plist-put (copy-sequence row) :weights '(1 2)) :min-width 4) :width 30)))
    ;; Too narrow for its children: stacked.
    (should (equal (agent-ui-test-aue-draw (plist-put (copy-sequence row) :min-width 20) :width 30)
                   (concat "╭────────────────────────────╮\n"
                           "│ A                          │\n│ one                        │\n"
                           "│                            │\n"
                           "│ B                          │\n│ two                        │\n│ lines                      │\n"
                           "╰────────────────────────────╯"))))
  ;; A column without a border.
  (should (equal (agent-ui-test-aue-draw '(:type "panel" :border :false
                                   :children ((:type "text" :text "x") (:type "text" :text "y"))))
                 "x\n\ny")))

;; doom-ht6.156
(ert-deftest agent-ui-components/panel-its-title-in-its-border ()
  "A panel with a border has its title in its top border, not over it, in
the title's face, cut with … when narrow, its newlines spaces; each nested
panel its own, its children not given it.  No title, or a blank one: a
plain border.  Without a border, or no room for a character of it: over
it.  A caption still over it.  Left out (CTX's :untitled, a canvas's lone
panel): a plain border, a nested panel's its own."
  (let* ((panel (lambda (title &rest props)
                  (append (list :type "panel"
                                :children '((:type "panel" :title "Inner" :children ((:type "text" :text "x")))))
                          (and title (list :title title))
                          props)))
         (drawn (lambda (component width &optional ctx)
                  (agent-ui-render component (append ctx (agent-ui-context :width width)))))
         (draw (lambda (&rest args) (substring-no-properties (apply drawn args)))))
    (should (equal (funcall draw (funcall panel "Alerts") 20)
                   (concat "╭─ Alerts ─────────╮\n"
                           "│ ╭─ Inner ──────╮ │\n"
                           "│ │ x            │ │\n"
                           "│ ╰──────────────╯ │\n"
                           "╰──────────────────╯")))
    (let ((text (funcall drawn (funcall panel "Alerts") 20)))
      (should (eq (get-text-property (string-search "Alerts" text) 'face text) 'agent-ui-title))
      (should (eq (get-text-property 0 'face text) 'agent-ui-muted)))
    ;; Narrow: cut with …, the border as wide; its newlines spaces.
    (should (string-prefix-p "╭─ IC aler… ─╮\n" (funcall draw (funcall panel "IC alerts: Datadog") 14)))
    (should (string-prefix-p "╭─ IC alerts ─╮\n" (funcall draw (funcall panel "IC\nalerts") 15)))
    ;; No title, or a blank one: plain.
    (should (string-prefix-p "╭──────────────────╮\n│ ╭─ Inner" (funcall draw (funcall panel nil) 20)))
    (should (string-prefix-p "╭──────────────────╮\n│ ╭─ Inner" (funcall draw (funcall panel "  ") 20)))
    ;; No room for a character of it: over it.
    (should (string-prefix-p "Alerts\n╭────╮\n" (funcall draw (funcall panel "Alerts") 6)))
    ;; Without a border: over it, a nested panel's in its own.
    (should (string-prefix-p "Alerts\n╭─ Inner" (funcall draw (funcall panel "Alerts" :border :false) 20)))
    ;; A caption: over it still.
    (should (string-prefix-p "2 firing\n╭─ Alerts ─"
                             (funcall draw (funcall panel "Alerts" :caption "2 firing") 20)))
    ;; Left out: plain, a nested panel's its own.
    (should (string-prefix-p "╭──────────────────╮\n│ ╭─ Inner"
                             (funcall draw (funcall panel "Alerts") 20 '(:untitled t))))))

(ert-deftest agent-ui-components/panel-nested-and-live ()
  ;; A panel in a panel; an animated child makes it animated.
  (let ((component '(:type "panel" :layout "row"
                   :children ((:type "panel" :border :false :children ((:type "text" :text "in")))
                              (:type "progress" :title "Wait")))))
    (should (string-match-p "│ in +│ Wait" (agent-ui-test-aue-draw component :width 60)))
    (should (agent-ui-animated-p component)))
  ;; Until its first animated child changes (doom-ijuj.14): a countdown's
  ;; next second, not a frame; a spinner beside it, each frame.
  (let* ((now 1800000000.2)
         (agent-ui-clock (lambda () now))
         (countdown '(:type "countdown" :since 1799999992.0))
         (still '(:type "text" :text "x")))
    (should (< (abs (- (agent-ui-animated-wait (list :type "panel" :children (list still countdown))) 0.3)) 1e-6))
    (should (eql (agent-ui-animated-wait (list :type "panel" :children (list countdown '(:type "progress")))) 0))
    (should-not (agent-ui-animated-wait (list :type "panel" :children (list still)))))
  ;; A child's buttons get its id (they change it).
  (let (seen)
    (cl-letf (((symbol-function 'agent-ui-ask-change) (lambda (ctx _patch) (setq seen (plist-get ctx :id)))))
      (let ((text (agent-ui-render '(:type "panel" :children ((:id "q" :type "choice" :question "?" :options ("a"))))
                                   (agent-ui-context :width 40 :id "outer"))))
        (funcall (get-text-property (string-search "( ) a" text) 'agent-ui-action text))
        (should (equal seen "q"))))))

(ert-deftest agent-ui-components/panel-wrong ()
  (should (string-match-p "child 2 (text): text: text is required"
                          (agent-ui-test-aue-error '(:type "panel" :children ((:type "text" :text "x") (:type "text"))))))
  (should (string-match-p "child 1 must be a component" (agent-ui-test-aue-error '(:type "panel" :children ("x")))))
  (should (string-match-p "two children are \"a\""
                          (agent-ui-test-aue-error '(:type "panel" :children ((:id "a" :type "text" :text "x")
                                                                      (:type "panel" :children ((:id "a" :type "text" :text "y"))))))))
  (should (string-match-p "weights are a positive number for each child"
                          (agent-ui-test-aue-error '(:type "panel" :weights (1) :children ((:type "text" :text "x") (:type "text" :text "y"))))))
  (should (string-match-p "nest 2 deep at most"
                          (let ((agent-ui-panel-depth 2))
                            (agent-ui-test-aue-error '(:type "panel" :children ((:type "panel" :children ((:type "panel" :children ()))))))))))

(ert-deftest agent-ui-components/panel-empty ()
  "No children (shown empty, appended to later): its placeholder, row or
column, bordered or not (it broke working out widths for none)."
  (dolist (component '((:type "panel" :layout "row") (:type "panel" :children ())
                     (:type "panel" :layout "row" :border :false)))
    (let ((text (agent-ui-test-aue-draw component :width 30)))
      (should-not (string-search "⚠" text))
      (should (string-search "no components" text))))
  ;; Bordered: its sides in line with its frame (the text wasn't padded).
  (dolist (width '(100 60 24))
    (let ((lines (split-string (agent-ui-test-aue-draw '(:type "panel" :border t :children ()) :width width) "\n")))
      (should (= (length lines) 3))
      (dolist (line lines)
        (should (= (string-width line) width)))
      (should (string-match-p "\\`│ no components +│\\'" (nth 1 lines))))))

(ert-deftest agent-ui-components/panel-never-under-a-column ()
  "However narrow: no child laid out at 0 columns or less (they hung, or
broke), the border left out where it can't fit, every line within the width."
  (let ((calls 0)
        (truncate (symbol-function 'truncate-string-to-width))
        (row '(:type "panel" :layout "row" :min-width 0
               :children ((:type "text" :text "Build ok") (:type "text" :text "Tests ok")
                          (:type "text" :text "Lint ok"))))
        (nested '(:type "panel" :children ((:type "panel" :children ((:type "panel" :children ((:type "text" :text "hi")))))))))
    (cl-letf (((symbol-function 'truncate-string-to-width)
               (lambda (&rest args)
                 (when (> (cl-incf calls) 100000) (error "a loop"))
                 (apply truncate args))))
      (dolist (width (number-sequence 1 20))
        (dolist (component (list row nested))
          (let ((text (agent-ui-test-aue-draw component :width width)))
            (should-not (string-search "⚠" text))
            (dolist (line (split-string text "\n"))
              (should (<= (string-width line) (max width 1))))))))
    ;; Wide enough: its border, as before.
    (should (string-prefix-p "╭" (agent-ui-test-aue-draw row :width 30)))))

;; doom-ht6.159
(ert-deftest agent-ui-components/panel-a-row-of-boxes-no-line-between ()
  "A row whose children are all panels with a border (boxes, each framed
already): a blank between them, not a │, as text and in the GUI's SVG.
With any other child (a text, a borderless panel), its │ kept."
  (let ((box (lambda (title &rest more)
               ;; MORE first: its properties over the defaults.
               (append more (list :type "panel" :title title :children '((:type "text" :text "x"))))))
        (row (lambda (&rest children)
               (list :type "panel" :layout "row" :border :false :min-width 8 :children children))))
    (should (equal (agent-ui-test-aue-draw (funcall row (funcall box "A") (funcall box "B")) :width 30)
                   (concat "╭─ A ───────╮   ╭─ B ────────╮\n"
                           "│ x         │   │ x          │\n"
                           "╰───────────╯   ╰────────────╯")))
    (should (equal (agent-ui-test-aue-draw (funcall row (funcall box "A") '(:type "text" :title "B" :text "y")) :width 30)
                   (concat "╭─ A ───────╮ │ B\n"
                           "│ x         │ │ y\n"
                           "╰───────────╯ │")))
    (should (string-prefix-p "╭─ A ───────╮ │ B\n│ x         │ │ x"
                             (agent-ui-test-aue-draw (funcall row (funcall box "A") (funcall box "B" :border :false))
                                                     :width 30)))
    ;; In the GUI, boxes holding charts: their charts cut in lines, a blank
    ;; between them, no line; a chart beside a text: a line between.
    (let ((gui (lambda (component)
                 (mapcar #'substring-no-properties
                         (split-string (agent-ui-render component (agent-ui-context :width 60 :graphic t
                                                                                     :char-width 8 :line-height 16))
                                       "\n")))))
      (let ((boxes (funcall gui (funcall row (funcall box "A" :children '((:type "chart" :values (1 3 2))))
                                         (funcall box "B")))))
        (should (> (length boxes) 3))
        (should (string-search "╮   ╭" (car boxes)))
        (dolist (line boxes)
          (should-not (string-search "│ │ │" line))))
      (dolist (line (funcall gui (funcall row '(:type "chart" :values (1 3 2)) '(:type "text" :text "x"))))
        ;; Its blanks after it trimmed (no border).
        (should (string-match-p " │\\( \\|$\\)" line))))))

(defun agent-ui-test-panel--images (text)
  "The images TEXT shows, whole or a slice of each: their specs, once each."
  (let ((pos 0) (found nil))
    (while (< pos (length text))
      (pcase (get-text-property pos 'display text)
        ((and `(image . ,_) image) (push image found))
        (`((slice . ,_) ,image) (push image found)))
      (setq pos (or (next-single-property-change pos 'display text) (length text))))
    (seq-uniq found #'eq)))

(ert-deftest agent-ui-components/panel-row-with-chips-stays-text ()
  "A GUI row whose images are a line high at most (a tags component's chips):
text, its children's marks and buttons there to press, each line its
width's pixels (drawn as one SVG, none could be pressed).  With no image
at all: text, its buttons there too."
  (let* ((ctx (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16))
         (gui (agent-ui-render '(:type "panel" :layout "row" :min-width 8
                                 :children ((:type "files" :files ("a.el" "b.el") :select (:question "Which?" :multiple t))
                                            (:type "tags" :tags ("bug" "docs") :select (:question "Labels?" :multiple t))))
                               ctx))
         (lines (split-string gui "\n"))
         (chips (seq-find (lambda (line) (string-search "[bug] [docs]" line)) lines)))
    ;; Lines of text, the chips images among them.
    (should (> (length lines) 3))
    (should chips)
    (should (eq (car (get-text-property (string-search "[bug]" chips) 'display chips)) 'image))
    (should (string-search "[ ]" gui))
    ;; Pressable: the files' marks, the chips.
    (should (get-text-property (string-search "[ ]" gui) 'keymap gui))
    (should (get-text-property (string-search "[bug]" chips) 'keymap chips))
    ;; Each line as wide as the panel, to the pixel: its borders in line.
    (dolist (line lines)
      (should (= (agent-ui-panel--pixels line 8) (* 60 8)))))
  ;; Without an image: text, its children's buttons kept.
  (let ((gui (agent-ui-render '(:type "panel" :layout "row" :min-width 8
                                :children ((:type "text" :text "a") (:type "choice" :question "?" :options ("x"))))
                              (agent-ui-context :width 60 :graphic t))))
    (should-not (text-property-not-all 0 (length gui) 'display nil gui))
    (should (text-property-any 0 (length gui) 'keymap agent-ui-button-map gui)))
  (let ((ctx (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16))
        (chip (lambda (h) (propertize "[bug]" 'display (list 'image :type 'svg :scale 1
                                                              :data (format "<svg width=\"40\" height=\"%d\"/>" h))))))
    ;; A line high, as wide as its columns: inline.
    (should (agent-ui-panel--inline-p (concat "a " (funcall chip 16) "\nb") 10 ctx))
    (should (agent-ui-panel--inline-p (concat "x" (propertize " " 'display '(space :width (3)))) 10 ctx))
    ;; A line of text wider than its room: inline still (cut to it).
    (should (agent-ui-panel--inline-p (concat (funcall chip 16) "\nabcdefghijklmnop") 10 ctx))
    ;; Taller, wider than its room, no images' sizes known: not.
    (should-not (agent-ui-panel--inline-p (funcall chip 17) 10 ctx))
    (should-not (agent-ui-panel--inline-p (concat "abcdefgh " (funcall chip 16)) 10 ctx))
    (should-not (agent-ui-panel--inline-p "x" 10 (agent-ui-context :width 60 :graphic t :char-width nil)))
    ;; A slice of a taller image: not (a row of one, as before).
    (should-not (agent-ui-panel--inline-p (propertize "pic" 'display (list '(slice 0 0 20 16) '(image :type svg :data "<svg/>")))
                                          10 ctx))))

(ert-deftest agent-ui-components/panel-a-childs-files-by-full-names ()
  "A panel's children's files, and their :here folders, by their full names
in the agent's directory, as its own: a redraw elsewhere finds them
\(doom-ht6.46)."
  (agent-ui-test-aue-canvas
    (let* ((dir (file-name-as-directory (make-temp-file (agent-ui-test-tmp-file "agent-dir-") t)))
           (agent-ui-file-directory dir))
      (agent-ui-show '(:id "p" :type "panel"
                       :children ((:id "c" :type "code" :file "notes.txt")
                                  (:id "f" :type "files" :files ("a.el")))))
      (should (equal (plist-get (agent-ui-get "c") :file) (expand-file-name "notes.txt" dir)))
      (should (equal (plist-get (agent-ui-get "f") :dir) dir)))))

(ert-deftest agent-ui-components/panel-a-child-replaced-its-ids-checked ()
  "A panel's child replaced by one whose own children have an id taken:
refused, the canvas as it was (doom-ht6.58)."
  (agent-ui-test-aue-canvas
    (agent-ui-show '(:id "x" :type "text" :text "top"))
    (agent-ui-show '(:id "p" :type "panel" :children ((:id "c" :type "text" :text "child"))))
    (should (string-match-p "the id \"x\" is taken"
                            (agent-ui-error-message
                             (should-error (agent-ui-show '(:id "c" :type "panel" :children ((:id "x" :type "text" :text "again"))))
                                           :type 'agent-ui-error))))
    (should (equal (plist-get (agent-ui-get "c") :text) "child"))
    (should (equal (plist-get (agent-ui-get "x") :text) "top"))))

(ert-deftest agent-ui-components/panel-a-child-without-an-id ()
  "A panel's child without an id: given one by its place (PANEL.N, its own
children the same, not one taken), so its buttons and keys change it, not
its panel; kept as the panel changes (doom-ht6.51)."
  (agent-ui-test-aue-canvas
    (agent-ui-show '(:id "p" :type "panel"
                     :children ((:type "table" :columns ("A") :rows (("x") ("y")))
                                (:id "p.2" :type "text" :text "taken")
                                (:type "text" :text "third")
                                (:type "panel" :children ((:type "text" :text "deep"))))))
    (should (equal (mapcar (lambda (e) (plist-get e :id)) (agent-ui-components))
                   '("first" "p" "p.1" "p.2" "p.3" "p.4" "p.4.1")))
    ;; Its table sorted: the child changed, the panel accepting it.
    (agent-ui-update "p.1" '(:sort "A" :descending t))
    (should (eq (plist-get (agent-ui-get "p.1") :descending) t))
    ;; The panel changed: its children's ids as they were.
    (agent-ui-update "p" '(:title "P"))
    (should (equal (plist-get (agent-ui-get "p.3") :text) "third"))
    ;; Shown with no id at all: its children named after the id made.
    (let ((id (agent-ui-show '(:type "panel" :children ((:type "text" :text "x"))))))
      (should (equal (plist-get (car (plist-get (agent-ui-get id) :children)) :id) (concat id ".1"))))))

(ert-deftest agent-ui-components/panel-borderless-keeps-its-images ()
  "Without a border, in the GUI: a row's chart cut in lines, and an image line in
a column, kept (trimming the lines' spaces deleted them: an image is a
space showing it); plain lines still trimmed."
  (let* ((ctx (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16))
         (row (agent-ui-render '(:type "panel" :layout "row" :border :false
                                 :children ((:type "chart" :title "Latency" :values (1 3 2 5 4))
                                            (:type "text" :text "hello")))
                               ctx))
         (column (agent-ui-render '(:type "panel" :border :false
                                    :children ((:type "chart" :values (1 3 2)) (:type "text" :text "hi")))
                                  ctx)))
    (should (agent-ui-panel--image-p row))
    (should (agent-ui-panel--image-p column))
    (should (string-match-p "^hi$" (substring-no-properties column))))
  (should (equal (agent-ui-panel--trim-right "ab   ") "ab"))
  (let ((image (concat "x " (propertize " " 'display '(space :width (3))))))
    (should (equal (agent-ui-panel--trim-right image) image))))

(ert-deftest agent-ui-components/panel-gui-row-children-fit-their-columns ()
  "A GUI row with a chart: each child's text fitted to its column (a long
title ran across the line between them into the next child)."
  (let* ((lines (split-string (agent-ui-render '(:type "panel" :layout "row"
                                                 :children ((:type "table" :title "Slowest tests in the parser module this week"
                                                                   :columns ("Test" "Result") :rows (("lexer" "passed") ("parser" "failed")))
                                                            (:type "chart" :title "Latency" :values (1 3 2 5 4))))
                                               (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16))
                              "\n"))
         (text (mapconcat #'substring-no-properties lines "\n")))
    ;; Each line as wide as the panel, to the pixel.
    (dolist (line lines)
      (should (= (agent-ui-panel--pixels line 8) (* 60 8))))
    ;; The table's column: 26 of 60 (border and separator out), the line
    ;; between after it on every line.
    (dolist (line (cdr (butlast lines)))
      (should (equal (substring (substring-no-properties line) 28 31) " │ ")))
    ;; The title wrapped in its column, every word of it: it was cut, its
    ;; end gone (doom-ny5).
    (should-not (string-search "…" text))
    (dolist (word '("Slowest" "week" "parser" "failed"))
      (should (string-search word text)))))

(ert-deftest agent-ui-components/panel-its-border-beside-an-image ()
  "An image in a bordered panel, in the GUI: both sides kept for a
fractional width (a formula's: counted as Emacs shows it, whole). One
taller than a line: cut into slices a line high each, the image padded to
whole lines (itself in their middle), the sides the font's │ on every line
\(beside a tall line they had gaps, drawn as images they didn't align). One
that can't be cut (scaled): sides as tall, drawn."
  (let ((agent-ui--types (copy-hash-table agent-ui--types)))
    (agent-ui-define picture "An SVG, W by H." :props ((w number "Width") (h number "Height") (scale number "Scale"))
      :text (lambda (props _ctx)
              (concat "  " (propertize "pic" 'display (list 'image :type 'svg :scale (or (plist-get props :scale) 1) :ascent 'center
                                                            :data (format "<svg width=\"%s\" height=\"%s\"/>"
                                                                          (plist-get props :w) (plist-get props :h)))))))
    (let* ((ctx (agent-ui-context :width 30 :graphic t :char-width 8 :line-height 16))
           (lines (lambda (w h &optional scale)
                    (cdr (butlast (split-string (agent-ui-render (list :type "panel" :children (list (list :type "picture" :w w :h h :scale scale)))
                                                                 ctx)
                                                "\n")))))
           (display (lambda (text) (get-text-property (string-search "pic" text) 'display text))))
      (should (equal (agent-ui-panel--image-size '(image :type svg :scale 1 :data "<svg width=\"102.87\" height=\"16\"/>"))
                     '(102 . 16)))
      ;; A line high: one line, the font's sides; 102.87 counted 102.
      (let ((flat (funcall lines 102.87 16)))
        (should (= (length flat) 1))
        (should (string-prefix-p "│   pic" (substring-no-properties (car flat))))
        (should (string-suffix-p " │" (substring-no-properties (car flat))))
        (should (= (agent-ui-panel--pixels (car flat) 8) (* 30 8))))
      ;; 39 high: 3 lines of 16 (48: 4 above and 5 below), the sides text.
      (let ((tall (funcall lines 102 39)))
        (should (= (length tall) 3))
        (dolist (line tall)
          (should (string-prefix-p "│ " (substring-no-properties line)))
          (should (string-suffix-p " │" (substring-no-properties line)))
          (should-not (get-text-property 0 'display line))
          (should (= (agent-ui-panel--pixels line 8) (* 30 8))))
        (should (equal (mapcar (lambda (line) (car (funcall display line))) tall)
                       '((slice 0 0 102 16) (slice 0 16 102 16) (slice 0 32 102 16))))
        (let ((padded (cadr (funcall display (car tall)))))
          (should-not (plist-member (cdr padded) :background))
          (should (string-match-p "\\`<svg [^>]*width=\"102\" height=\"48\"><g transform=\"translate(0 4)\"><svg width=\"102\" height=\"39\"/>"
                                  (plist-get (cdr padded) :data))))
        ;; Its indent on the first line, blanks on the others.
        (should (string-prefix-p "│   " (substring-no-properties (cadr tall)))))
      ;; Scaled, it isn't cut: its sides drawn as tall.
      (let* ((tall (funcall lines 80 78 0.5)))
        (should (= (length tall) 1))
        (should (string-match-p "<line x1=\"4.0\" x2=\"4.0\" y1=\"0\" y2=\"39\""
                                (plist-get (cdr (get-text-property 0 'display (car tall))) :data))))))
  ;; A snapshot draws a slice: the SVG in a box of its size, moved up to it.
  (let* ((image (agent-ui-image (create-image "<svg width=\"20\" height=\"32\"/>" 'svg t)))
         (line (propertize "pic" 'display (list '(slice 0 16 20 16) image)))
         (svg (agent-ui-snapshot-svg line (agent-ui-context :width 10 :graphic t :char-width 8 :line-height 16))))
    (should (string-match-p "<svg x=\"8\" y=\"8\" width=\"20\" height=\"16\"><g transform=\"translate(0 -16)\"><svg width=\"20\" height=\"32\"/></g></svg>" svg))))

(ert-deftest agent-ui-components/panel-an-image-line-in-its-border ()
  ;; An image's line padded to the panel's width: a filler to its last
  ;; column's end, spaces, the border's right side.
  (let* ((image (lambda (w) (propertize "img" 'display (list 'image :type 'svg :scale 1
                                                             :data (format "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"16\"/>" w)))))
         (ctx (agent-ui-context :width 20 :graphic t :char-width 8 :line-height 16))
         (lines (agent-ui-panel--lines (concat (funcall image 45) "\nab") 10 ctx))
         (line (car lines)))
    ;; 45 px: 6 columns, 3 px of filler, 4 spaces.
    (should (equal (substring-no-properties line) "img     "))
    (should (equal (get-text-property 3 'display line) '(space :width (3))))
    (should (= (agent-ui-panel--pixels line 8) 80))
    (should (equal (cadr lines) "ab        "))
    ;; Wider than its room: as it is.
    (should (equal (substring-no-properties (car (agent-ui-panel--lines (funcall image 200) 10 ctx))) "img"))
    ;; A fraction of a pixel (a formula's 102.87): as Emacs shows it (38),
    ;; padded to its column's end exactly.
    (let ((line (car (agent-ui-panel--lines (propertize "img" 'display (list 'image :type 'svg :scale 1 :data "<svg width=\"38.87\" height=\"16\"/>"))
                                            10 ctx))))
      (should (= (agent-ui-panel--pixels line 8) 80))
      (should (equal (get-text-property 3 'display line) '(space :width (2))))))
  ;; A chart in a column panel, in the GUI: both sides of the border.
  (let* ((gui (agent-ui-render '(:type "panel" :children ((:type "chart" :values (1 3 2))))
                               (agent-ui-context :width 30 :graphic t :char-width 8 :line-height 16)))
         (chart-line (seq-find #'agent-ui-panel--image-p (split-string gui "\n"))))
    (should (string-prefix-p "│ " (substring-no-properties chart-line)))
    (should (string-suffix-p " │" (substring-no-properties chart-line)))
    (should (= (agent-ui-panel--pixels chart-line 8) (* 30 8)))))

(ert-deftest agent-ui-components/panel-a-change-draws-only-the-child-changed ()
  "One child of a panel changed (updated, a source's line): that child drawn
again, the others (code, a table) as last drawn, the panel as it would be
whole.  Every child was drawn again (21 children: 15-22 ms and 7 MB each
change; code fontified, a table measured).  g draws them all again."
  (agent-ui-test-aue-canvas
    (agent-ui-show '(:id "p" :type "panel"
                     :children ((:id "a" :type "text" :text "one")
                                (:id "src" :type "code" :code "int x = 1;" :language "c")
                                (:id "t" :type "table" :columns ("A" "B") :rows (("1" "2"))))))
    (with-current-buffer canvas (agent-ui--flush))
    (let ((drawn nil))
      (cl-letf* ((render (symbol-function 'agent-ui-render))
                 ((symbol-function 'agent-ui-render)
                  (lambda (component ctx)
                    (push (plist-get component :type) drawn)
                    (funcall render component ctx))))
        (agent-ui-update "a" '(:text "two"))
        (with-current-buffer canvas (agent-ui--flush))
        (should (member "text" drawn))
        (should-not (member "code" drawn))
        (should-not (member "table" drawn))
        (with-current-buffer canvas
          (should (agent-ui-test-aue--same-drawing-p (agent-ui-test-aue--region "p")
                                                     (agent-ui-test-aue--drawn-whole "p"))))
        ;; g: all of them.
        (setq drawn nil)
        (agent-ui-canvas-redraw canvas)
        (should (member "code" drawn))
        (should (member "table" drawn))))))

(ert-deftest agent-ui-components/panel-a-frame-draws-only-its-animated-children ()
  "A panel animated by a child: its frames draw that child again, the others
\(code, a table) as last drawn, not anew; the panel drawn as it would be
whole (doom-ht6.113)."
  (agent-ui-test-aue-canvas
    (agent-ui-show '(:id "p" :type "panel"
                     :children ((:id "bar" :type "progress" :title "Build")
                                (:id "src" :type "code" :code "int x = 1;" :language "c")
                                (:id "t" :type "table" :columns ("A" "B") :rows (("1" "2"))))))
    (with-current-buffer canvas (agent-ui--flush))
    (save-window-excursion
      (switch-to-buffer canvas)
      ;; Each frame drawn: a slow one (CI's) put off the next.
      (let ((agent-ui-animation-share 1000)
            (drawn nil))
        (cl-letf* ((render (symbol-function 'agent-ui-render))
                   ((symbol-function 'agent-ui-render)
                    (lambda (component ctx)
                      (push (plist-get component :type) drawn)
                      (funcall render component ctx))))
          (dotimes (_ 5) (agent-ui--frame canvas)))
        (should (= (seq-count (lambda (type) (equal type "progress")) drawn) 5))
        (should (<= (seq-count (lambda (type) (equal type "code")) drawn) 1))
        (should (<= (seq-count (lambda (type) (equal type "table")) drawn) 1)))
      (should (agent-ui-test-aue--same-drawing-p (agent-ui-test-aue--region "p")
                                                 (agent-ui-test-aue--drawn-whole "p")))
      ;; Changed: its children drawn anew.
      (agent-ui-update "p" '(:children ((:id "bar" :type "progress" :title "Build")
                                        (:id "src" :type "code" :code "int y = 2;" :language "c"))))
      (agent-ui--flush)
      (agent-ui--frame canvas)
      (should (string-search "int y = 2;" (substring-no-properties (agent-ui-test-aue--region "p"))))
      (should (agent-ui-test-aue--same-drawing-p (agent-ui-test-aue--region "p")
                                                 (agent-ui-test-aue--drawn-whole "p"))))))

;; doom-ht6.171
(ert-deftest agent-ui-components/panel-a-spinner-beside-a-chart-not-one-image ()
  "A GUI row with an animated child (a running step's spinner) beside a
chart: not one SVG with it, made anew each frame, the chart's part too
\(librsvg rendered the whole row every 0.15 s, Emacs's image cache grew by
50 MB a second): text, the chart's image cut in lines a line high, the
very same image each frame (an `equal' one drawn anew); the steps text."
  (let* ((ctx (agent-ui-context :width 80 :graphic t :char-width 8 :line-height 16))
         (row (lambda (status)
                `(:type "panel" :layout "row" :min-width 8
                  :children ((:id "jobs" :type "steps" :steps ((:name "build" :status "done")
                                                               (:name "test" :status ,status)))
                             (:id "latency" :type "chart" :title "p95" :values (1 3 2 5 4))))))
         (images (lambda (text)
                   (let ((pos 0) (found nil))
                     (while (< pos (length text))
                       (pcase (get-text-property pos 'display text)
                         (`(image . ,_) (push (get-text-property pos 'display text) found))
                         (`((slice . ,_) ,image) (push image found)))
                       (setq pos (or (next-single-property-change pos 'display text) (length text))))
                     (seq-uniq found #'eq))))
         (agent-ui--memo (make-hash-table :test #'equal))
         (one (agent-ui-render (funcall row "running") (plist-put (copy-sequence ctx) :tick 1)))
         (two (agent-ui-render (funcall row "running") (plist-put (copy-sequence ctx) :tick 2))))
    ;; The steps as text, the chart's title too.
    (should (string-match-p "✓ build" (substring-no-properties one)))
    (should (string-match-p "● test" (substring-no-properties one)))
    (should (string-search "p95" (substring-no-properties one)))
    ;; The chart's image alone: in lines a line high, each as wide as the
    ;; panel to the pixel (its border in line).
    (should (= (length (funcall images one)) 1))
    (should (string-match-p "<polyline" (plist-get (cdr (car (funcall images one))) :data)))
    (dolist (line (split-string one "\n"))
      (should (agent-ui-panel--line-high-p line 80 ctx))
      (should (= (agent-ui-panel--pixels line 8) (* 80 8))))
    (should (> (seq-count (lambda (line) (agent-ui-panel--image-p line)) (split-string one "\n")) 1))
    ;; The next frame: the very same image.
    (should (eq (car (funcall images one)) (car (funcall images two))))
    ;; Drawn outside a frame: one equal to it, the same to Emacs's cache.
    (let ((agent-ui--memo nil))
      (should (equal (funcall images (agent-ui-render (funcall row "running") ctx)) (funcall images one))))
    ;; Nothing animated: lines too, the chart's image one equal to it.
    (let* ((agent-ui--memo nil)
           (done (agent-ui-render (funcall row "done") ctx)))
      (should (> (length (split-string done "\n")) 3))
      (should (equal (funcall images done) (funcall images one)))))
  ;; A child whose image can't be cut (scaled) beside a spinner: drawn as one
  ;; SVG, its padding cut off, in lines a line high.
  (let ((agent-ui--types (copy-hash-table agent-ui--types)))
    (agent-ui-define picture "An SVG, scaled." :props ((w number "Width"))
      :text (lambda (props _ctx)
              (propertize "pic" 'display (list 'image :type 'svg :scale 0.5 :ascent 'center
                                               :data (format "<svg width=\"%s\" height=\"78\"/>" (plist-get props :w))))))
    (let* ((ctx (agent-ui-context :width 40 :graphic t :char-width 8 :line-height 16))
           (lines (split-string (agent-ui-render '(:type "panel" :layout "row" :border :false :min-width 8
                                                   :children ((:type "steps" :steps ((:name "a" :status "running")))
                                                              (:type "picture" :w 80)))
                                                 ctx)
                                "\n")))
      (dolist (line lines)
        (should (agent-ui-panel--line-high-p line 40 ctx)))
      (let* ((first (car lines))
             (at (text-property-not-all 0 (length first) 'display nil first))
             (display (get-text-property at 'display first)))
        ;; Its column, the row's last: 19 of 40 (a │ between), from its top;
        ;; 78 high, 5 lines.
        (should (equal (car display) '(slice 0 0 152 16)))
        (should (= (length lines) 5))
        (should (string-match-p "\\`<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"152\" height=\"80\"><g transform=\"translate(-8 -8)\">"
                                (plist-get (cdr (cadr display)) :data)))
        (should (string-search "<svg x=\"8\" y=\"8\" width=\"80\" height=\"78\"/>" (plist-get (cdr (cadr display)) :data)))
        ;; On the buffer's background, none of its own: a block of the
        ;; theme's where the buffer's isn't it (solaire-mode's).
        (should-not (string-match-p "<rect width=\"100%\" height=\"100%\" rx=\"6\""
                                    (plist-get (cdr (cadr display)) :data)))))))

;; doom-ijuj.12
(ert-deftest agent-ui-components/panel-a-row-with-a-chart-each-child-its-own-lines ()
  "A GUI row of a table and a gauge, nothing animated: text, each child its
own lines, the gauge's image cut in lines a line high.  A child changed
\(a dashboard's loading title, every second): drawn again as a canvas
draws a changed component, the others' images the very same, not
rendered again.  The row was one SVG, every child in it, the table's
title too: made anew at any change, librsvg rendering the whole row again
each second.  A choice beside a chart: its buttons there to press.  In a
terminal: no image."
  (let* ((ctx (agent-ui-context :width 80 :graphic t :char-width 8 :line-height 16))
         (row (lambda (title)
                `(:type "panel" :layout "row" :min-width 8
                  :children ((:id "tests" :type "table" :title ,title :columns ("Test" "Result")
                              :rows (("lexer" "passed") ("parser" "failed")))
                             (:id "dirty" :type "gauge" :title "Unsaved" :value 3 :max 20)))))
         (before (make-hash-table :test #'equal))
         (one (let ((agent-ui--memo before))
                (agent-ui-render (funcall row "Tests") ctx)))
         (two (let ((agent-ui--memo-before before)
                    (agent-ui--memo (make-hash-table :test #'equal)))
                (agent-ui-render (funcall row "Tests  ⟳ loading, 1s") ctx))))
    ;; The table as text, its new title too.
    (should (string-search "lexer" (substring-no-properties one)))
    (should (string-search "loading, 1s" (substring-no-properties two)))
    ;; The gauge's image alone, the table's text in none: in lines a line
    ;; high, each as wide as the panel to the pixel (its border in line).
    (should (= (length (agent-ui-test-panel--images one)) 1))
    (should-not (string-search "lexer" (plist-get (cdr (car (agent-ui-test-panel--images one))) :data)))
    (dolist (line (split-string two "\n"))
      (should (agent-ui-panel--line-high-p line 80 ctx))
      (should (= (agent-ui-panel--pixels line 8) (* 80 8))))
    (should (> (seq-count #'agent-ui-panel--image-p (split-string two "\n")) 1))
    ;; The table's title changed: the gauge's image the very same.
    (should (eq (car (agent-ui-test-panel--images one)) (car (agent-ui-test-panel--images two))))
    ;; In a terminal: text, no image.
    (should-not (agent-ui-test-panel--images (agent-ui-render (funcall row "Tests") (agent-ui-context :width 80)))))
  ;; A choice beside a chart: its buttons there to press (in one SVG of the
  ;; row, they weren't).
  (let ((gui (agent-ui-render '(:type "panel" :layout "row" :min-width 8
                                :children ((:type "chart" :values (1 3 2)) (:type "choice" :question "?" :options ("x"))))
                              (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16))))
    (should (agent-ui-panel--image-p gui))
    (should (text-property-any 0 (length gui) 'keymap agent-ui-button-map gui))))

;; doom-ht6.172
(ert-deftest agent-ui-components/panel-its-lines-beside-images-in-their-line ()
  "A panel showing images, in the GUI: its border's sides and corners, and
the │ between a row's children, SVGs of the font's glyphs a line high.
The font's reach past their line (│ 2 pixels above and below it): Emacs
drew every line of the panel again at each change in its window, a
chart's slices too (15 ms a spinner's frame).  Their text the same
underneath, the same image on every line; without an image, or the font
not known, the font's glyphs."
  (let* ((ctx (agent-ui-context :width 40 :graphic t :char-width 8 :line-height 16
                                :font-size 13 :font-ascent 12))
         (svg (lambda (line pos)
                (let ((display (get-text-property pos 'display line)))
                  (and (eq (car-safe display) 'image) (plist-get (cdr display) :data)))))
         ;; The glyph at POS of LINE drawn as an SVG a line high: its data.
         (art (lambda (line pos glyph)
                (let ((data (funcall svg line pos)))
                  (and data
                       (string-match-p "\\`<svg width=\"[0-9]+\" height=\"16\"" data)
                       (string-search (format "&#%d;" glyph) data)
                       data))))
         (lines (split-string (agent-ui-render '(:type "panel" :children ((:type "chart" :values (1 3 2)))) ctx)
                              "\n"))
         (top (car lines))
         (bottom (car (last lines)))
         (body (cdr (butlast lines))))
    ;; Its corners.
    (should (funcall art top 0 ?╭))
    (should (funcall art top (1- (length top)) ?╮))
    (should-not (get-text-property 1 'display top))
    (should (funcall art bottom 0 ?╰))
    (should (funcall art bottom (1- (length bottom)) ?╯))
    ;; Its sides, on every line: the same image, the font's │ under it, the
    ;; panel as wide as ever.
    (should (> (length body) 1))
    (dolist (line body)
      (should (equal (funcall art line 0 ?│) (funcall art (car body) 0 ?│)))
      (should (funcall art line (1- (length line)) ?│))
      (should (string-prefix-p "│ " (substring-no-properties line)))
      (should (string-suffix-p " │" (substring-no-properties line)))
      (should (= (agent-ui-panel--pixels line 8) (* 40 8))))
    (dolist (line lines)
      (should (agent-ui-panel--line-high-p line 40 ctx)))
    ;; A spinner beside a chart: the │ between them too.
    (let* ((agent-ui--memo (make-hash-table :test #'equal))
           (row (split-string (agent-ui-render '(:type "panel" :layout "row" :border :false :min-width 8
                                                 :children ((:type "steps" :steps ((:name "a" :status "running")))
                                                            (:type "chart" :values (1 3 2))))
                                               ctx)
                              "\n")))
      (dolist (line row)
        (let ((at (string-search " │ " (substring-no-properties line))))
          (should at)
          (should (funcall art line at ?│)))))
    ;; Text alone: the font's glyphs.
    (let ((text (split-string (agent-ui-render '(:type "panel" :children ((:type "text" :text "plain"))) ctx) "\n")))
      (dolist (line text)
        (should-not (text-property-not-all 0 (length line) 'display nil line))))
    ;; The font not known: the font's glyphs too.
    (let ((lines (split-string (agent-ui-render '(:type "panel" :children ((:type "chart" :values (1 3 2))))
                                                (agent-ui-context :width 40 :graphic t :char-width 8 :line-height 16))
                               "\n")))
      (should-not (get-text-property 0 'display (car lines)))
      (should-not (get-text-property 0 'display (cadr lines))))))

;; doom-xe5m
(ert-deftest agent-ui-components/panel-nested-each-side-its-own-image ()
  "Bordered panels nested, an image in them, in the GUI: each one's sides
an image of its own on every line, as tall as the line: a text line high
\(a chart, cut into slices), or taller (a scaled image, never cut).  The
same object, `eq', on both, Emacs showed them as one: a side missing, the
line two columns short."
  (let ((agent-ui--types (copy-hash-table agent-ui--types)))
    (agent-ui-define picture "An SVG, 80 by 78, at half its size."
      :text (lambda (_props _ctx)
              (propertize "pic" 'display '(image :type svg :scale 0.5 :ascent center
                                                 :data "<svg width=\"80\" height=\"78\"/>"))))
    (let* ((ctx (agent-ui-context :width 40 :graphic t :char-width 8 :line-height 16 :font-size 13 :font-ascent 12))
           (body (lambda (child)
                   (seq-filter (lambda (line) (string-prefix-p "│ │ │ " (substring-no-properties line)))
                               (split-string (agent-ui-render
                                              `(:type "panel" :children
                                                ((:type "panel" :children ((:type "panel" :children (,child))))))
                                              ctx)
                                             "\n"))))
           (check (lambda (line height)
                    (let ((end (length line)))
                      (should (string-suffix-p " │ │ │" (substring-no-properties line)))
                      (dolist (at (list 0 2 4 (- end 6) (- end 4) (- end 2)))
                        (let ((side (get-text-property at 'display line)))
                          (should (eq (car-safe side) 'image))
                          (should (equal (agent-ui-panel--image-size side) (cons 16 height))))
                        ;; Two characters, the image's own run.
                        (should (= (next-single-property-change at 'display line end) (+ at 2))))
                      (should (= (agent-ui-panel--pixels line 8) (* 40 8))))))
           (chart (funcall body '(:type "chart" :values (1 3 2))))
           (picture (funcall body '(:type "picture"))))
      (should (> (length chart) 1))
      (dolist (line chart)
        (funcall check line 16))
      (should (= (length picture) 1))
      (funcall check (car picture) 39))))

(defun agent-ui-test-panel--frames (component ctx)
  "COMPONENT drawn in CTX as an animation's first three frames.
Each in the same memo (`agent-ui--memo'), checked against its drawing
whole (its marks aside).  A list of the three, marks and all."
  (let ((agent-ui--memo (make-hash-table :test #'equal)))
    (mapcar (lambda (tick)
              (let* ((ctx (plist-put (copy-sequence ctx) :tick tick))
                     (frame (agent-ui-render component ctx))
                     (unmarked (copy-sequence frame)))
                (remove-list-of-text-properties 0 (length unmarked) '(agent-ui-same) unmarked)
                (should (equal-including-properties
                         unmarked (let ((agent-ui--memo nil)) (agent-ui-render component ctx))))
                frame))
            '(1 2 3))))

(defun agent-ui-test-panel--kept (frames)
  "Whether each line of FRAMES' last is drawn as in the one before.
Marked the same (`agent-ui-same', the same mark at both ends, as
`agent-ui--same-mark-p' reads it): the canvas leaves it as it is, not
compared.  A list of (LINE . KEPT)."
  (let ((last (car (last frames)))
        (before (car (last frames 2))))
    (cl-loop for line in (split-string last "\n")
             for other in (split-string before "\n")
             for mark = (and (> (length line) 0) (get-text-property 0 'agent-ui-same line))
             collect (cons line (and mark
                                     (eq mark (get-text-property (1- (length line)) 'agent-ui-same line))
                                     (> (length other) 0)
                                     (eq mark (get-text-property 0 'agent-ui-same other))
                                     t)))))

(defun agent-ui-test-panel--slice (line)
  "The image LINE shows a slice of, if it does."
  (let ((pos 0) (found nil))
    (while (and (not found) (< pos (length line)))
      (pcase (get-text-property pos 'display line)
        (`((slice . ,_) ,image) (setq found image)))
      (setq pos (or (next-single-property-change pos 'display line) (length line))))
    found))

;; doom-ijuj.11
(ert-deftest agent-ui-components/panel-a-frame-cuts-a-tall-image-once ()
  "A bordered panel with an image taller than a line (a chart) and an
animated child (a spinner): in its frames, the image's slices are last
frame's, marked the same, the very same image in them, none made.  Cut
again each frame, the chart's whole SVG was copied into a new one, its
slices framed and compared anew; the panel drawn as it would be whole."
  (let* ((ctx (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16
                                :font-size 13 :font-ascent 12))
         (panel '(:type "panel"
                  :children ((:id "jobs" :type "steps" :steps ((:name "build" :status "running")))
                             (:id "latency" :type "chart" :values (1 3 2 5 4)))))
         (frames (agent-ui-test-panel--frames panel ctx))
         (image (seq-some #'agent-ui-test-panel--slice (split-string (car frames) "\n")))
         (sliced (seq-filter (lambda (line) (agent-ui-test-panel--slice (car line)))
                             (agent-ui-test-panel--kept frames))))
    (should image)
    (should (> (length sliced) 1))
    ;; Every slice's line kept, the very same image in it as at first.
    (dolist (line sliced)
      (should (cdr line))
      (should (eq (agent-ui-test-panel--slice (car line)) image)))
    ;; The slices' image made in the first frame alone.
    (let ((agent-ui--memo (make-hash-table :test #'equal))
          (made nil))
      (cl-letf* ((create (symbol-function 'create-image))
                 ((symbol-function 'create-image)
                  (lambda (&rest args) (push (car args) made) (apply create args))))
        (dolist (tick '(1 2 3))
          (setq made nil)
          (agent-ui-render panel (plist-put (copy-sequence ctx) :tick tick))
          (should (eq (and (seq-find (lambda (data) (string-search "<g transform=\"translate(0 " data)) made) t)
                      (= tick 1))))))))

;; doom-ijuj.11
(ert-deftest agent-ui-components/panel-a-frame-keeps-its-still-lines ()
  "A row with an animated child (a spinner, a progress bar moving): in its
frames, a line of its children not animated (a table's) is last frame's,
marked the same, which the canvas doesn't compare; the row drawn as it
would be whole.  So are the lines of a panel around it (a jobs panel: its
steps beside a table, a line under them).  Its children's lines were
joined anew each frame, or padded anew by the panel around it, every line
of the row framed and compared anew (a progress bar's image inline in the
GUI, a branch of its own).  In a canvas, its frames compare only the lines
that can change."
  (let* ((rows (cl-loop for i below 30 collect (list (format "test-%d" i) "passed")))
         (panel `(:type "panel"
                  :children ((:id "row" :type "panel" :layout "row" :min-width 8
                              :children ((:id "jobs" :type "steps" :steps ((:name "build" :status "running")))
                                         (:id "t" :type "table" :columns ("Test" "Result") :rows ,rows)))
                             (:id "under" :type "text" :text "under")))))
    (let* ((gui (agent-ui-context :width 80 :graphic t :char-width 8 :line-height 16
                                  :font-size 13 :font-ascent 12))
           (bar '(:id "bar" :type "progress" :title "Build"))
           (row `(:type "panel" :layout "row" :min-width 8
                  :children (,bar (:id "t" :type "table" :columns ("Test" "Result") :rows ,(take 6 rows))))))
      (should (agent-ui-animated-p bar))
      ;; Each case: the lines beside nothing that moves, the one that does.
      (pcase-dolist (`(,case ,component ,ctx ,still ,moving)
                     `(("a nested panel, in the GUI" ,panel ,gui (3 17 29) "build")
                       ("a nested panel, as text" ,panel ,(agent-ui-context :width 80) (3 17 29) "build")
                       ("a row with a progress bar, in the GUI" ,row ,gui (3 4 5) "Build")))
        (ert-info (case :prefix "Case: ")
          (let* ((lines (agent-ui-test-panel--kept (agent-ui-test-panel--frames component ctx)))
                 (kept-p (lambda (text)
                           (cdr (seq-find (lambda (line) (string-search text (car line))) lines)))))
            ;; The progress bar's image a line high: the row as text.
            (when (eq component row)
              (should (seq-some (lambda (line) (agent-ui-panel--image-p (car line))) lines)))
            (dolist (i still)
              (should (funcall kept-p (format "test-%d" i))))
            (should-not (funcall kept-p moving))))))
    (agent-ui-test-aue-canvas
      (agent-ui-show (append '(:id "p") panel))
      (with-current-buffer canvas (agent-ui--flush))
      (save-window-excursion
        (switch-to-buffer canvas)
        ;; Each frame drawn: the first, the panel drawn anew at its
        ;; window's width, was slow enough on CI to put off the next 3.
        (let ((agent-ui-animation-share 1000)
              (compared 0))
          (agent-ui--frame canvas)
          (cl-letf* ((same (symbol-function 'agent-ui--same-chars-p))
                     ((symbol-function 'agent-ui--same-chars-p)
                      (lambda (&rest args) (cl-incf compared) (apply same args))))
            (dotimes (_ 3) (agent-ui--frame canvas)))
          ;; Its borders, the spinner's line, the blank between: not its
          ;; table's 30 rows.
          (should (< 0 compared (* 3 10))))
        (should (agent-ui-test-aue--same-drawing-p (agent-ui-test-aue--region "p")
                                                   (agent-ui-test-aue--drawn-whole "p")))))))

;;; agent-ui-panel-tests.el ends here
