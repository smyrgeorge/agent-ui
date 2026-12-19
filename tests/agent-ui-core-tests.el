;;; agent-ui-core-tests.el --- Tests for Agent UI: core  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-core.el: Agent UI's component types. Defining one, checking
;; a component against it, updating and appending, drawing it (in a terminal and
;; in the GUI) with its errors contained, JSON both ways, the catalog. Types of
;; the tests' own, forgotten after each test.

;;; Code:

(require 'agent-ui-test-helper)

;; ====== HELPERS ======

(defmacro agent-ui-test-aui (&rest body)
  "BODY with only the types it defines (the registry put back after)."
  (declare (indent 0))
  `(let ((agent-ui--types (make-hash-table :test #'eq)))
     ,@body))

(defun agent-ui-test-aui--meter ()
  "A type for the tests: meter, VALUE of MAX, as text and for the GUI."
  (agent-ui-define meter
    "A meter: VALUE of MAX."
    :props ((value number "Done so far" :default 0)
            (max number "The total" :required t)
            (label string "What's being done")
            (status (choice running done failed) "Its state" :default running)
            (marks list "Notes, added as they come")
            (loud boolean "Shouted" :default t))
    :example (:value 3 :max 12)
    :animated (lambda (props) (eq (plist-get props :status) 'running))
    :text (lambda (props _ctx)
            (format "%s/%s %s%s" (plist-get props :value) (plist-get props :max)
                    (plist-get props :status)
                    (if (plist-get props :loud) "!" "")))
    :gui (lambda (props _ctx) (format "GUI %s" (plist-get props :value)))))

(defun agent-ui-test-aui--message (fn &rest args)
  "The message of the `agent-ui-error' FN signals called with ARGS."
  (let ((err (should-error (apply fn args) :type 'agent-ui-error)))
    (agent-ui-error-message err)))

;; ====== DEFINING ======

(ert-deftest agent-ui-core/loaded ()
  (should (fboundp 'agent-ui-define))
  (should (featurep 'cl-lib))
  (should (natnump agent-ui-max-chars))
  (should (natnump agent-ui-max-rows)))

;; doom-ht6.153
(ert-deftest agent-ui-core/each-autoload-defined-by-its-library ()
  "Each (autoload \\='FN \"LIB\") in Agent UI's files names a function LIB
defines: one it doesn't (valid-image-p, from image) failed a panel with an
image in it, \"⚠ Autoloading file .../image.elc failed to define function
valid-image-p\", and the byte compiler says nothing of it."
  (let (missing)
    (dolist (file (directory-files agent-ui-test-root t "\\`agent-ui.*\\.el\\'"))
      (with-temp-buffer
        (insert-file-contents file)
        (goto-char (point-min))
        (while (re-search-forward "^(autoload '\\([^ ]+\\) \"\\([^\"]+\\)\"" nil t)
          (let ((fn (intern (match-string 1))) (lib (match-string 2)))
            (if (not (locate-library lib))
                (push (list fn lib "no such library") missing)
              (require (intern lib))
              (unless (and (fboundp fn) (not (autoloadp (symbol-function fn))))
                (push (list fn lib (file-name-nondirectory file)) missing)))))))
    (should-not missing)))

(ert-deftest agent-ui-core/a-type-defined ()
  (agent-ui-test-aui
    (should (eq (agent-ui-test-aui--meter) 'meter))
    (should (equal (agent-ui-types) '(meter)))
    (let ((type (agent-ui-type 'meter)))
      (should (equal (agent-ui-type-doc type) "A meter: VALUE of MAX."))
      (should (equal (mapcar #'agent-ui-prop-key (agent-ui-type-props type))
                     '(:value :max :label :status :marks :loud)))
      ;; Its file, for a type the agent made and the user keeps.
      (should (equal (agent-ui-type-file type) (or load-file-name buffer-file-name)))
      ;; By name as a string too (JSON's).
      (should (eq (agent-ui-type "meter") type)))
    ;; Again: replaced, not added.
    (agent-ui-define meter "Another." :text (lambda (_p _c) ""))
    (should (equal (agent-ui-types) '(meter)))
    (should (equal (agent-ui-type-doc (agent-ui-type 'meter)) "Another."))
    (agent-ui-undefine 'meter)
    (should-not (agent-ui-types))))

(ert-deftest agent-ui-core/a-bad-type-refused ()
  (agent-ui-test-aui
    ;; Each says what's wrong; none is registered.
    (should (string-match-p "no :text"
                            (agent-ui-test-aui--message #'agent-ui--register 'x "Doc.")))
    (should (string-match-p "a-z"
                            (agent-ui-test-aui--message #'agent-ui--register 'Bad_Name "Doc." :text #'ignore)))
    (should (string-match-p "no documentation"
                            (agent-ui-test-aui--message #'agent-ui--register 'x nil :text #'ignore)))
    (should (string-match-p "no property may be named title"
                            (agent-ui-test-aui--message #'agent-ui--register 'x "Doc." :text #'ignore
                                                :props '((title string "Clashes")))))
    (should (string-match-p "kind colour"
                            (agent-ui-test-aui--message #'agent-ui--register 'x "Doc." :text #'ignore
                                                :props '((c colour "Bad kind")))))
    (should (string-match-p "only :default and :required"
                            (agent-ui-test-aui--message #'agent-ui--register 'x "Doc." :text #'ignore
                                                :props '((v number "V" :min 0)))))
    (should (string-match-p "named twice"
                            (agent-ui-test-aui--message #'agent-ui--register 'x "Doc." :text #'ignore
                                                :props '((v number "V") (v string "W")))))
    ;; A default of the wrong kind; an example that doesn't check.
    (should (string-match-p "v must be a number"
                            (agent-ui-test-aui--message #'agent-ui--register 'x "Doc." :text #'ignore
                                                :props '((v number "V" :default "no")))))
    (should (string-match-p "unknown property \"w\""
                            (agent-ui-test-aui--message #'agent-ui--register 'x "Doc." :text #'ignore
                                                :props '((v number "V")) :example '(:w 1))))
    (should-not (agent-ui-types))
    ;; The macro: an unknown key, when it's expanded.
    (should-error (macroexpand '(agent-ui-define x "Doc." :txt ignore)))))

(ert-deftest agent-ui-core/an-unknown-type ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (should (equal (agent-ui-test-aui--message #'agent-ui-type "metre")
                   "unknown type \"metre\"; types: meter"))
    (should (equal (agent-ui-test-aui--message #'agent-ui-type nil)
                   "no type given; types: meter"))))

;; ====== CHECKING ======

(ert-deftest agent-ui-core/an-component-checked ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    ;; Defaults filled; :id, :type, :title left out; a choice's string a symbol.
    (should (equal (agent-ui-check 'meter '(:id "m" :type "meter" :title "T" :max 12 :status "done"))
                   '(:value 0 :max 12 :label nil :status done :marks nil :loud t)))
    ;; JSON's false: a boolean's nil, not its default.
    (should (null (plist-get (agent-ui-check 'meter '(:max 1 :loud :false)) :loud)))
    ;; false in a list: kept, for the type to show.
    (should (equal (plist-get (agent-ui-check 'meter '(:max 1 :marks ("a" :false))) :marks)
                   '("a" :false)))))

(ert-deftest agent-ui-core/a-wrong-component-explained ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (should (equal (agent-ui-test-aui--message #'agent-ui-check 'meter '(:max 12 :total 3))
                   "meter: unknown property \"total\"; its properties: value, max, label, status, marks, loud"))
    (should (equal (agent-ui-test-aui--message #'agent-ui-check 'meter '(:max "twelve"))
                   "meter: max must be a number, not \"twelve\""))
    (should (equal (agent-ui-test-aui--message #'agent-ui-check 'meter '(:max 1 :status "paused"))
                   "meter: status must be one of: running, done, failed, not \"paused\""))
    (should (equal (agent-ui-test-aui--message #'agent-ui-check 'meter '(:max 1 :loud "yes"))
                   "meter: loud must be a boolean, not \"yes\""))
    (should (equal (agent-ui-test-aui--message #'agent-ui-check 'meter '(:max 1 :marks 3))
                   "meter: marks must be a list, not 3"))
    (should (equal (agent-ui-test-aui--message #'agent-ui-check 'meter '(:value 1))
                   "meter: max is required"))
    (should (string-match-p "an object of properties"
                            (agent-ui-test-aui--message #'agent-ui-check 'meter '(1 2 3))))))

;; A type's own check: after each property's.
(ert-deftest agent-ui-core/a-types-own-check ()
  (agent-ui-test-aui
    (agent-ui-define pair "Two numbers, A below B."
      :props ((a number "A" :default 0) (b number "B" :default 1))
      :check (lambda (props)
               (unless (< (plist-get props :a) (plist-get props :b))
                 (agent-ui--fail "pair: a must be below b"))
               (plist-put props :sum (+ (plist-get props :a) (plist-get props :b))))
      :text (lambda (props _c) (format "%s" (plist-get props :sum))))
    (should (equal (agent-ui-check 'pair '(:a 2 :b 5)) '(:a 2 :b 5 :sum 7)))
    (should (equal (agent-ui-test-aui--message #'agent-ui-check 'pair '(:a 5 :b 2))
                   "pair: a must be below b"))
    ;; What it returns is what's drawn.
    (should (equal (agent-ui-render '(:type "pair" :a 1 :b 2) (agent-ui-context)) "3"))))

;; ====== CHANGING ======

(ert-deftest agent-ui-core/an-component-updated ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (let ((component '(:id "m" :type "meter" :max 12 :value 3 :label "a")))
      ;; Replaced, added; nil (JSON's null) back to its default; :id kept.
      (should (equal (agent-ui-merge component '(:id "m" :value 7 :status "done" :label nil))
                     '(:id "m" :type "meter" :max 12 :value 7 :status "done")))
      ;; The component given isn't changed.
      (should (equal component '(:id "m" :type "meter" :max 12 :value 3 :label "a")))
      ;; Its type, as a string or a symbol: the same, so allowed; another, not.
      (should (agent-ui-merge component '(:type meter)))
      (should (string-match-p "can't change the type"
                              (agent-ui-test-aui--message #'agent-ui-merge component '(:type "table")))))))

(ert-deftest agent-ui-core/lists-appended-to ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (let ((component '(:type "meter" :max 1 :marks ("a"))))
      (should (equal (plist-get (agent-ui-append-to component '(:id "m" :marks ("b" "c"))) :marks)
                     '("a" "b" "c")))
      ;; None yet: after its default (none).
      (should (equal (plist-get (agent-ui-append-to '(:type "meter" :max 1) '(:marks ("b"))) :marks)
                     '("b")))
      (should (equal (agent-ui-test-aui--message #'agent-ui-append-to component '(:value 3))
                     "meter: only lists can be appended to (marks)")))
    ;; A type's own way of appending.
    (agent-ui-define keyed "Rows by key."
      :props ((rows list "Rows"))
      :append (lambda (component patch)
                (plist-put (copy-sequence component) :rows (list (plist-get patch :rows))))
      :text (lambda (_p _c) ""))
    (should (equal (agent-ui-append-to '(:type "keyed" :rows (1)) '(:rows (2)))
                   '(:type "keyed" :rows ((2)))))))

;; ====== DRAWING ======

(ert-deftest agent-ui-core/an-component-drawn ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (let ((component '(:id "m" :type "meter" :title "Build" :value 3 :max 12)))
      ;; In a terminal: its text, under its title in the title's face.
      (let ((text (agent-ui-render component (agent-ui-context))))
        (should (equal (substring-no-properties text) "Build\n3/12 running!"))
        (should (eq (get-text-property 0 'face text) 'agent-ui-title)))
      ;; In the GUI: its :gui.
      (should (equal (substring-no-properties
                      (agent-ui-render component (agent-ui-context :graphic t)))
                     "Build\nGUI 3"))
      ;; No title: no line for it.
      (should (equal (substring-no-properties
                      (agent-ui-render '(:type "meter" :max 1 :loud :false) (agent-ui-context)))
                     "0/1 running")))
    ;; A type without :gui draws its text in the GUI.
    (agent-ui-define plain "Text." :text (lambda (_p _c) "plain\n\n"))
    (should (equal (agent-ui-render '(:type "plain") (agent-ui-context :graphic t))
                   "plain"))))

;; doom-nwj.105, doom-ny5
(ert-deftest agent-ui-core/a-title-fits ()
  "A component's title too long for the width is wrapped onto lines above
it, every word read, in its face, for every type (it was one line cut with
…, its rest nowhere; before that, never cut: 56 columns at 20)."
  (agent-ui-test-aui
    (agent-ui-define plain "Text." :text (lambda (_p _c) "body"))
    (let ((title "A rather long title for what this component is all about"))
      (dolist (width '(10 20 40))
        (let* ((text (substring-no-properties
                      (agent-ui-render (list :type "plain" :title title) (agent-ui-context :width width))))
               (lines (split-string text "\n")))
          (should-not (string-search "…" text))
          (should (equal (car (last lines)) "body"))
          (should (equal (split-string title) (split-string (string-join (butlast lines) " "))))
          (dolist (line lines) (should (<= (string-width line) width)))))
      (should (equal (substring-no-properties (agent-ui-render (list :type "plain" :title title) (agent-ui-context :width 20)))
                     "A rather long title\nfor what this\ncomponent is all\nabout\nbody"))
      ;; Its face on each of its lines.
      (let ((text (agent-ui-render (list :type "plain" :title title) (agent-ui-context :width 20))))
        (should (eq (get-text-property (string-search "component" text) 'face text) 'agent-ui-title)))
      ;; Room for it: one line.
      (let ((text (agent-ui-render (list :type "plain" :title title) (agent-ui-context :width 80))))
        (should (equal (substring-no-properties text) (concat title "\nbody")))
        (should (eq (get-text-property 0 'face text) 'agent-ui-title)))
      ;; Its newlines: spaces (it was two lines).
      (should (equal (substring-no-properties (agent-ui-render '(:type "plain" :title "Two\nlines") (agent-ui-context :width 40)))
                     "Two lines\nbody"))
      ;; A title of megabytes: its lines capped, the last ending with ….
      (let ((lines (split-string (substring-no-properties
                                  (agent-ui-render (list :type "plain" :title (make-string 100000 ?t))
                                                   (agent-ui-context :width 40)))
                                 "\n")))
        (should (= (length lines) (1+ agent-ui-max-cell-lines)))
        (should (string-suffix-p "t…" (nth (1- agent-ui-max-cell-lines) lines)))))))

(ert-deftest agent-ui-core/the-context-given ()
  (agent-ui-test-aui
    (let (seen)
      (agent-ui-define spy "Spy." :text (lambda (_p ctx) (setq seen ctx) ""))
      (agent-ui-render '(:type "spy") (agent-ui-context :width 42 :tick 7))
      (should (equal seen '(:width 42 :graphic nil :tick 7 :char-width 8 :line-height 16))))))

(ert-deftest agent-ui-core/errors-drawn-in-place ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (agent-ui-define broken "Fails." :text (lambda (_p _c) (error "Boom")))
    (agent-ui-define wrong "Not text." :text (lambda (_p _c) 42))
    (cl-flet ((draw (component)
                (let ((text (agent-ui-render component (agent-ui-context))))
                  (should (eq (get-text-property (1- (length text)) 'face text) 'agent-ui-error))
                  (substring-no-properties text))))
      ;; Nothing signals: each error is the component's drawing.
      (should (equal (draw '(:type "nope")) "⚠ unknown type \"nope\"; types: broken, meter, wrong"))
      (should (equal (draw '(:type "meter" :max "x"))
                     "⚠ meter: max must be a number, not \"x\""))
      (should (equal (draw '(:type "broken" :title "B")) "B\n⚠ Boom"))
      (should (equal (draw '(:type "wrong")) "⚠ wrong: its drawing returned 42, not text")))))

(ert-deftest agent-ui-core/a-long-drawing-cut ()
  (agent-ui-test-aui
    (agent-ui-define long "Long." :text (lambda (_p _c) (make-string 50 ?x)))
    (let* ((agent-ui-max-chars 10)
           (text (agent-ui-render '(:type "long") (agent-ui-context))))
      (should (equal (substring-no-properties text) "xxxxxxxxxx\n… 40 characters more"))
      (should (eq (get-text-property (1- (length text)) 'face text) 'agent-ui-muted)))))

(ert-deftest agent-ui-core/cut-at-a-line-s-end ()
  "Past `agent-ui-max-chars', cut at the end of the last line that fits, not
in a line (a frame's line, a table's row)."
  (agent-ui-define capped "Lines." :props ((lines integer "How many")) :text
    (lambda (props _ctx)
      (mapconcat (lambda (i) (format "line %02d" i)) (number-sequence 1 (plist-get props :lines)) "\n")))
  (unwind-protect
      (let ((agent-ui-max-chars 30))
        ;; 7 characters a line, 8 with its newline: 3 lines fit, a 4th would end at 31.
        (should (equal (substring-no-properties (agent-ui-render '(:type "capped" :lines 6) (agent-ui-context)))
                       "line 01\nline 02\nline 03\n… 24 characters more"))
        ;; A line longer than it all: cut in it.
        (let ((agent-ui-max-chars 4))
          (should (equal (substring-no-properties (agent-ui-render '(:type "capped" :lines 2) (agent-ui-context)))
                         "line\n… 11 characters more"))))
    (agent-ui-undefine 'capped)))

(ert-deftest agent-ui-core/a-whole-type-isn-t-cut ()
  "A type drawn whole (`:whole': it keeps its size in bounds itself) isn't cut
at `agent-ui-max-chars'."
  (agent-ui-define whole-one "Long." :props () :whole t
    :text (lambda (_props _ctx) (make-string 50 ?x)))
  (unwind-protect
      (let ((agent-ui-max-chars 10))
        (should (agent-ui-type-whole (agent-ui-type 'whole-one)))
        (should (equal (substring-no-properties (agent-ui-render '(:type "whole-one") (agent-ui-context)))
                       (make-string 50 ?x))))
    (agent-ui-undefine 'whole-one)))

;; doom-ht6.156
(ert-deftest agent-ui-core/a-type-framing-its-title ()
  "A type whose :framed says so: its title not over it but given to its
drawing (CTX's :border-title), its caption over it still, not given to
what it draws in it.  Saying no, failing, or a title left out (CTX's
:untitled): its title over it, or nowhere."
  (agent-ui-define framed-one "Framed." :props ((frame boolean "In its frame" :default t)
                                                 (broken boolean "Its :framed failing"))
    :framed (lambda (component _ctx)
              (when (eq (plist-get component :broken) t) (error "Broken"))
              (not (eq (plist-get component :frame) :false)))
    :text (lambda (_props ctx)
            (format "[%s] %s" (plist-get ctx :border-title)
                    (substring-no-properties (agent-ui-render '(:type "text" :text "in") ctx)))))
  (unwind-protect
      (let ((draw (lambda (component &rest ctx)
                    (substring-no-properties (agent-ui-render component (append ctx (agent-ui-context)))))))
        (should (functionp (agent-ui-type-framed (agent-ui-type 'framed-one))))
        (should (equal (funcall draw '(:type "framed-one" :title "Its\ntitle")) "[Its title] in"))
        (should (equal (funcall draw '(:type "framed-one" :title "T" :caption "c")) "c\n[T] in"))
        (should (equal (funcall draw '(:type "framed-one" :title "T" :frame :false)) "T\n[nil] in"))
        (should (equal (funcall draw '(:type "framed-one" :title "T" :broken t)) "T\n[nil] in"))
        (should (equal (funcall draw '(:type "framed-one" :title "T") :untitled t) "[nil] in"))
        ;; Not a parent's: a type without :framed drawn in it isn't given it.
        (should (equal (funcall draw '(:type "text" :title "T" :text "x") :border-title "Parent") "T\nx")))
    (agent-ui-undefine 'framed-one)))

(ert-deftest agent-ui-core/animated ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (agent-ui-define always "Spins." :animated t :text (lambda (_p _c) ""))
    (should (agent-ui-animated-p '(:type "meter" :max 1)))
    (should-not (agent-ui-animated-p '(:type "meter" :max 1 :status "done")))
    (should (agent-ui-animated-p '(:type "always")))
    ;; Unknown or wrong: not animated (it's drawn as an error).
    (should-not (agent-ui-animated-p '(:type "nope")))
    (should-not (agent-ui-animated-p '(:type "meter")))))

;; doom-ijuj.14
(ert-deftest agent-ui-core/animated-wait ()
  "How long a component's drawing stays as it is: 0 each frame (:animated
t), the seconds its type's :animated says, nil when it isn't animated."
  (agent-ui-test-aui
    (agent-ui-define always "Spins." :animated t :text (lambda (_p _c) ""))
    (agent-ui-define later "Changes in SECONDS, if any." :props ((seconds any "When it changes"))
      :animated (lambda (props) (plist-get props :seconds))
      :text (lambda (_p _c) ""))
    (should (eql (agent-ui-animated-wait '(:type "always")) 0))
    (should (eql (agent-ui-animated-wait '(:type "later" :seconds 4.5)) 4.5))
    (should (eql (agent-ui-animated-wait '(:type "later" :seconds -1)) 0))
    (should (eql (agent-ui-animated-wait '(:type "later" :seconds t)) 0))
    (should-not (agent-ui-animated-wait '(:type "later")))
    (should (agent-ui-animated-p '(:type "later" :seconds 60)))
    (should-not (agent-ui-animated-p '(:type "later")))
    (should-not (agent-ui-animated-wait '(:type "nope")))))

(ert-deftest agent-ui-core/format-duration-wait ()
  "Seconds until a duration shows otherwise: its next second under an
hour, its next minute past it; counting up or down."
  (cl-flet ((near (a b) (< (abs (- a b)) 1e-9)))
    ;; 8s, then 9s at 8.5.
    (should (near (agent-ui-format-duration-wait 8.2) 0.3))
    (should (equal (agent-ui-format-duration (+ 8.2 0.3 0.01)) "9s"))
    ;; Down: 8s, then 7s below 7.5.
    (should (near (agent-ui-format-duration-wait 8.2 t) 0.7))
    (should (equal (agent-ui-format-duration (- 8.2 0.7 0.01)) "7s"))
    ;; 59m 59s, then 1h 00m.
    (should (near (agent-ui-format-duration-wait 3599.2) 0.3))
    ;; 1h 02m, then 1h 03m at 3779.5; down, 1h 01m below 3719.5.
    (should (near (agent-ui-format-duration-wait 3725) 54.5))
    (should (equal (agent-ui-format-duration (+ 3725 54.5 0.01)) "1h 03m"))
    (should (near (agent-ui-format-duration-wait 3725 t) 5.5))
    (should (equal (agent-ui-format-duration (- 3725 5.5 0.01)) "1h 01m"))
    ;; Down from 1h 00m: 59m 59s below 3599.5.
    (should (near (agent-ui-format-duration-wait 3600.2 t) 0.7))
    (should (equal (agent-ui-format-duration (- 3600.2 0.7 0.01)) "59m 59s"))
    ;; Hours past an end: up to a minute, not a frame.
    (should (> (agent-ui-format-duration-wait 11000.6) 30))))

;; ====== HELPERS FOR TYPES ======

(ert-deftest agent-ui-core/helpers ()
  (should (equal (agent-ui-wrap "aaa bbb ccc" 7) "aaa bbb\nccc"))
  (should (equal (agent-ui-wrap "short\nlines kept" 20) "short\nlines kept"))
  ;; A word too long: within it.
  (should (equal (agent-ui-wrap "abcdefghij" 4) "abcd\nefgh\nij"))
  ;; Wide characters: by their width.
  (should (equal (agent-ui-wrap "日本語 日本語" 6) "日本語\n日本語"))
  (should (equal (get-text-property 0 'face (agent-ui-wrap (propertize "aa bb" 'face 'bold) 2)) 'bold))
  ;; Narrower than a character, or no width: a character a line, never stuck
  ;; (it looped forever; a loop now fails instead of hanging the tests).
  (let ((calls 0)
        (head (symbol-function 'agent-ui--wrap-head)))
    (cl-letf (((symbol-function 'agent-ui--wrap-head)
               (lambda (&rest args)
                 (when (> (cl-incf calls) 1000) (error "agent-ui-wrap loops"))
                 (apply head args))))
      (should (equal (agent-ui-wrap "中文" 1) "中\n文"))
      (should (equal (agent-ui-wrap "ab" 0) "a\nb"))
      (should (equal (agent-ui-wrap "a 😀b" -3) "a\n😀\nb"))
      (should (equal (agent-ui-wrap "中 x" 1) "中\nx"))))
  ;; Spaces at a cut dropped, a word's end at the width, the last line's.
  (should (equal (agent-ui-wrap "aaa   bbb ccc " 3) "aaa\nbbb\nccc"))
  (should (equal (agent-ui-pad "ab" 4) "ab  "))
  (should (equal (agent-ui-pad "ab" 4 'right) "  ab"))
  (should (equal (agent-ui-pad "ab" 5 'center) " ab  "))
  (should (equal (agent-ui-pad "abcdef" 4) "abc…"))
  (should (equal (agent-ui-format-number 3.0) "3"))
  (should (equal (agent-ui-format-number 2.5) "2.5"))
  ;; Under 1: 3 significant digits (2 decimals read 0.004 as 0).
  (should (equal (agent-ui-format-number 0.004) "0.004"))
  (should (equal (agent-ui-format-number 0.0112) "0.0112"))
  (should (equal (agent-ui-format-number 0.00005) "0.00005"))
  (should (equal (agent-ui-format-number -0.0123) "-0.0123"))
  (should (equal (agent-ui-format-number 0.5) "0.5"))
  (should (equal (agent-ui-format-number 1234.5678) "1234.57"))
  (should (equal (agent-ui-format-number 12) "12"))
  (should (equal (mapcar #'agent-ui-cell '(nil t :false 1.5 "x")) '("" "true" "false" "1.5" "x")))
  ;; The spinner: a dot (a coding font's, not braille from a fallback font)
  ;; whose colour glows: its face's, on the background, all of it at tick 0,
  ;; a fifth half a cycle later, its other attributes kept (doom-43m).
  (cl-letf (((symbol-function 'agent-ui-background) (lambda () "#000000"))
            ((symbol-function 'agent-ui-color) (lambda (_face) "#ffffff")))
    (cl-flet ((glow (tick) (get-text-property 0 'face (agent-ui-spinner (agent-ui-context :tick tick) 'bold))))
      (should (equal (agent-ui-spinner (agent-ui-context :tick 3)) "●"))
      (should (equal (glow 0) '((:foreground "#ffffff") bold)))
      (should (equal (glow 4) '((:foreground "#333333") bold)))
      (should (equal (glow 8) (glow 0)))
      (should (equal (glow 2) (glow 6)))
      (should (equal (car (get-text-property 0 'face (agent-ui-spinner (agent-ui-context))))
                     '(:foreground "#ffffff")))
      (should (eq (cadr (get-text-property 0 'face (agent-ui-spinner (agent-ui-context)))) 'agent-ui-accent))
      ;; In a terminal of 8 or 16 colours (the context's :colors), no glow:
      ;; its blends were that terminal's black half the time, the spinner
      ;; blinking out; its face's own colour.  256 and more glow; 0 (none
      ;; known: batch) too.
      (should (eq (get-text-property 0 'face (agent-ui-spinner (agent-ui-context :tick 4 :colors 8) 'bold)) 'bold))
      (should (eq (get-text-property 0 'face (agent-ui-spinner (agent-ui-context :tick 4 :colors 16) 'bold)) 'bold))
      (should (equal (get-text-property 0 'face (agent-ui-spinner (agent-ui-context :tick 4 :colors 256) 'bold))
                     (glow 4)))
      (should (equal (get-text-property 0 'face (agent-ui-spinner (agent-ui-context :tick 4 :colors 0) 'bold))
                     (glow 4)))))
  ;; Another set, without a glow.
  (let ((agent-ui-spinner-frames '("◌" "○" "◎"))
        (agent-ui-spinner-pulse nil))
    (should (equal (agent-ui-spinner (agent-ui-context :tick 5)) "◎"))
    (should (eq (get-text-property 0 'face (agent-ui-spinner (agent-ui-context :tick 5) 'bold)) 'bold))))

;; ====== JSON ======

(ert-deftest agent-ui-core/a-long-line-wrapped-quickly ()
  "A line of megabytes wrapped as quickly as a page: walked once, only as far
as `agent-ui-max-chars', the rest left as it is, cut when drawn (each pass
measured and copied the rest of the line: a 3 MB text took minutes, Emacs
frozen)."
  (agent-ui-test-aui
    (agent-ui-define wrapped "Wrapped." :props ((text string "Text"))
      :text (lambda (props ctx) (agent-ui-wrap (plist-get props :text) (plist-get ctx :width))))
    (let* ((words (mapconcat (lambda (i) (format "w%d" (% i 10))) (number-sequence 1 1000000) " "))
           (calls 0)
           (head (symbol-function 'agent-ui--wrap-head))
           (start (float-time))
           text)
      (should (> (length words) 2900000))
      (cl-letf (((symbol-function 'agent-ui--wrap-head)
                 (lambda (&rest args) (cl-incf calls) (apply head args))))
        (setq text (agent-ui-render (list :type "wrapped" :text words) (agent-ui-context :width 24))))
      ;; 0.1 s here; minutes before.
      (should (< (- (float-time) start) 1.5))
      ;; As far as it's drawn: a cut a line, no more.
      (should (< calls (/ agent-ui-max-chars 20)))
      (let ((lines (split-string (substring-no-properties text) "\n")))
        (should (equal (car lines) "w1 w2 w3 w4 w5 w6 w7 w8"))
        (should (cl-every (lambda (line) (<= (string-width line) 24)) (butlast lines)))
        (should (string-match-p "\\`… [0-9]+ characters more\\'" (car (last lines)))))
      ;; A line of one word: the same.
      (setq start (float-time))
      (should (string-prefix-p (concat (make-string 24 ?x) "\n")
                               (agent-ui-render (list :type "wrapped" :text (make-string 3000000 ?x))
                                                (agent-ui-context :width 24))))
      (should (< (- (float-time) start) 1.5)))))

(ert-deftest agent-ui-core/json-read ()
  (should (equal (agent-ui-parse-json
                  "{\"id\":\"t\",\"rows\":[[\"a\",1],[]],\"ok\":true,\"no\":false,\"reset\":null,\"o\":{\"k\":2}}")
                 '(:id "t" :rows (("a" 1) nil) :ok t :no :false :reset nil :o (:k 2))))
  ;; A null is there, as nil: an update's way of resetting.
  (should (plist-member (agent-ui-parse-json "{\"label\":null}") :label))
  (should (string-match-p "\\`bad JSON"
                          (agent-ui-test-aui--message #'agent-ui-parse-json "{\"id\":"))))

(ert-deftest agent-ui-core/json-written ()
  (should (equal (json-serialize
                  (agent-ui-to-json '(:id "t" :status done :rows (("a" 1) ("b" 2)) :none nil
                                      :yes t :no :false :o (:k :v))))
                 "{\"id\":\"t\",\"status\":\"done\",\"rows\":[[\"a\",1],[\"b\",2]],\"none\":null,\"yes\":true,\"no\":false,\"o\":{\"k\":\"v\"}}"))
  ;; Both ways: the same.
  (let ((component '(:type "table" :rows (("a" 1)) :title "T")))
    (should (equal (agent-ui-parse-json (json-serialize (agent-ui-to-json component)))
                   component))))

(ert-deftest agent-ui-core/json-written-a-count-by-index ()
  "An alist of numbers to atoms, a count by index: an object, its keys as
strings; a matrix's rows (lists starting with a number) still an array."
  (should (equal (json-serialize (agent-ui-to-json '(:tries ((0 . 2) (3 . 1)))))
                 "{\"tries\":{\"0\":2,\"3\":1}}"))
  (should (equal (json-serialize (agent-ui-to-json '(:values ((1 2) (3 4)))))
                 "{\"values\":[[1,2],[3,4]]}")))

(ert-deftest agent-ui-core/a-time-read ()
  "ISO 8601's and RFC 822's, as epoch seconds; what isn't one, nil."
  (should (= (agent-ui-time-seconds "2026-11-10T18:30:00Z") 1794335400.0))
  (should (= (agent-ui-time-seconds "2026-11-10T18:30:00.500Z") 1794335400.5))
  (should-not (agent-ui-time-seconds "soon")))

;; doom-ht6.161
(ert-deftest agent-ui-core/an-svg-printed-in-a-buffer-kept ()
  "An SVG image is printed in a buffer kept for it, not one made and killed
for each (`svg-image''s): an animated bar's GUI frame spent most of its
time killing them.  The same image as `svg-image' makes."
  (require 'svg)
  (let ((svg (svg-create 20 10)))
    (svg-rectangle svg 0 0 10 10 :fill "red")
    (agent-ui-svg-image svg)
    (let ((buffers (length (buffer-list)))
          (made 0))
      (cl-letf* ((generate (symbol-function 'generate-new-buffer))
                 ((symbol-function 'generate-new-buffer)
                  (lambda (&rest args) (cl-incf made) (apply generate args))))
        (let ((image (agent-ui-svg-image svg)))
          (should (= made 0))
          (should (= (length (buffer-list)) buffers))
          (should (equal (plist-get (cdr image) :data)
                         (plist-get (cdr (svg-image svg)) :data))))))))

;; ====== THE CATALOG ======

(ert-deftest agent-ui-core/the-catalog ()
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (agent-ui-define plain "Text." :text (lambda (_p _c) ""))
    (let ((catalog (agent-ui-catalog)))
      (should (equal (mapcar (lambda (e) (plist-get e :name)) catalog) '("meter" "plain")))
      (let ((meter (car catalog)))
        (should (equal (plist-get meter :doc) "A meter: VALUE of MAX."))
        (should (equal (aref (plist-get meter :props) 0)
                       '(:name "value" :kind "number" :doc "Done so far" :default 0)))
        (should (equal (aref (plist-get meter :props) 1)
                       '(:name "max" :kind "number" :doc "The total" :required t)))
        (should (equal (plist-get (aref (plist-get meter :props) 3) :kind)
                       "one of: running, done, failed"))
        (should (equal (plist-get meter :example) '(:type "meter" :value 3 :max 12))))
      ;; Without an example: none.
      (should-not (plist-member (cadr catalog) :example))
      ;; As JSON, for `agent-ui types'.
      (should (string-prefix-p "[{\"name\":\"meter\""
                               (json-serialize (vconcat catalog)))))))

;; ====== ACTIONS ======

(ert-deftest agent-ui-core/actions-drawn-as-buttons ()
  (agent-ui-test-aui
    (agent-ui-define plain "Text." :text (lambda (_p _c) "body"))
    (let* ((pressed nil)
           (agent-ui-action-function (lambda (prompt submit) (push (list prompt submit (current-buffer)) pressed)))
           (text (agent-ui-render '(:type "plain" :title "T"
                                    :actions ((:label "Retry" :prompt "Run the failing tests again")
                                              (:label "Log" :prompt "Show me the log" :submit t)))
                                  (agent-ui-context))))
      (should (equal (substring-no-properties text) "T\nbody\n⏵ Retry   ⏵ Log"))
      ;; Each its icon not underlined, its label underlined.
      (agent-ui-test-button text "Retry")
      (agent-ui-test-button text "Log")
      (should (string-match-p "put into the prompt \"Run the failing"
                              (get-text-property (string-search "⏵ Retry" text) 'help-echo text)))
      ;; Pressed: its prompt, sent or not, in the button's buffer.
      (with-temp-buffer
        (insert text)
        (goto-char (1+ (string-search "⏵ Log" text)))
        (agent-ui-button-press)
        (goto-char (1+ (string-search "⏵ Retry" text)))
        (agent-ui-button-press)
        (should (equal (mapcar #'butlast pressed)
                       '(("Run the failing tests again" nil) ("Show me the log" t))))
        (should (eq (nth 2 (car pressed)) (current-buffer)))))
    ;; None: no line for them.
    (should (equal (agent-ui-render '(:type "plain") (agent-ui-context)) "body"))))

(ert-deftest agent-ui-core/an-action-s-own-help ()
  "An action with a help: hovered, its help, then the prompt it puts (what
the agent gets, doom-ht6.124); one without, its prompt as before."
  (agent-ui-test-aui
    (agent-ui-define plain "Text." :text (lambda (_p _c) "body"))
    (let ((text (agent-ui-render '(:type "plain"
                                   :actions ((:label "Worktree" :prompt "worktree" :help "open its worktree")
                                             (:label "Retry" :prompt "Run it again")))
                                 (agent-ui-context))))
      (should (equal (get-text-property (string-search "⏵ Worktree" text) 'help-echo text)
                     "RET: open its worktree: put into the prompt \"worktree\""))
      (should (equal (get-text-property (string-search "⏵ Retry" text) 'help-echo text)
                     "RET: put into the prompt \"Run it again\"")))))

(ert-deftest agent-ui-core/actions-fit-the-width ()
  "Actions broken between their buttons to the width (one line of 44 columns
at 24: cut off by the canvas), each still a button."
  (agent-ui-test-aui
    (agent-ui-test-aui--meter)
    (let ((component '(:type "meter" :max 4 :actions ((:label "Fix them" :prompt "Fix")
                                                    (:label "Show the log" :prompt "log")
                                                    (:label "Re-run tests" :prompt "rerun")))))
      (dolist (width '(24 39 60))
        (let* ((text (agent-ui-render component (agent-ui-context :width width)))
               (lines (cdr (split-string text "\n"))))
          (should (cl-every (lambda (line) (<= (string-width line) width)) lines))
          (dolist (label '("⏵ Fix them" "⏵ Show the log" "⏵ Re-run tests"))
            (should (get-text-property (string-search label text) 'agent-ui-action text)))))
      (should (equal (cdr (split-string (substring-no-properties (agent-ui-render component (agent-ui-context :width 39))) "\n"))
                     '("⏵ Fix them   ⏵ Show the log" "⏵ Re-run tests"))))))

(ert-deftest agent-ui-core/wrong-actions-explained ()
  (cl-flet ((wrong (actions) (agent-ui-error-message
                              (should-error (agent-ui-check-actions actions) :type 'agent-ui-error))))
    (should (string-match-p "give an array" (wrong '(:label "x"))))
    (should (string-match-p "action 1 must be" (wrong '("x"))))
    (should (string-match-p "action 1's prompt must be text" (wrong '((:label "x")))))
    (should (string-match-p "action 1's label must be text" (wrong '((:label " " :prompt "p")))))
    (should (string-match-p "action 2 has \"run\"" (wrong '((:label "a" :prompt "p") (:label "b" :prompt "q" :run t)))))
    (should (string-match-p "submit is true or false" (wrong '((:label "a" :prompt "p" :submit "yes")))))
    (should (string-match-p "action 1's help must be text" (wrong '((:label "a" :prompt "p" :help 3)))))
    (should (string-match-p "at most 6" (wrong (make-list 7 '(:label "a" :prompt "p"))))))
  (should (agent-ui-check-actions '((:label "a" :prompt "p" :submit :false)))))


;; ====== BADGES ======

(defun agent-ui-test-auc-svg (text)
  "The SVG shown over TEXT (its display's data), or nil."
  (plist-get (cdr (get-text-property 0 'display text)) :data))

(ert-deftest agent-ui-core/pills ()
  "A pill: its text outlined [LABEL COUNT] or filled \" LABEL COUNT \" (as
wide), in its face; in the GUI a rounded tag over the same text, filled in
its colour or outlined on a tint."
  (let ((text (agent-ui-context :width 60))
        (gui (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16)))
    (should (equal (substring-no-properties (agent-ui-pill "bug" text :count 3)) "[bug 3]"))
    (should (equal (substring-no-properties (agent-ui-pill "bug" text :count 3 :filled t)) " bug 3 "))
    (should (eq (get-text-property 1 'face (agent-ui-pill "PASSED" text :face 'agent-ui-success)) 'agent-ui-success))
    (should (equal (get-text-property 1 'face (agent-ui-pill "P1" text :face 'agent-ui-error :filled t))
                   '(:inherit agent-ui-error :inverse-video t)))
    (should-not (agent-ui-test-auc-svg (agent-ui-pill "bug" text)))
    ;; The GUI's: as wide as its text, its words in it.
    (let* ((pill (agent-ui-pill "bug" gui :count 3))
           (svg (agent-ui-test-auc-svg pill)))
      (should (equal (substring-no-properties pill) "[bug 3]"))
      (should (string-match-p "<svg width=\"56\" height=\"16\"" svg))
      (should (string-match-p "<rect [^>]*rx=" svg))
      (should (string-match-p ">bug 3</text>" svg)))
    ;; Filled: its colour behind, the words in the background's.
    (let ((svg (agent-ui-test-auc-svg (agent-ui-pill "P1" gui :filled t :face 'agent-ui-error))))
      (should (string-match-p (format "fill=\"%s\"" (regexp-quote (agent-ui-color 'agent-ui-error))) svg))
      (should (string-match-p (format "<text fill=\"%s\"" (regexp-quote (agent-ui-background))) svg)))))

(ert-deftest agent-ui-core/pies ()
  "A pie: two columns, a quarter's glyph; in the GUI a circle and its slice
\(none at 0, a full disc at 1)."
  (let ((text (agent-ui-context :width 60))
        (gui (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16)))
    (should (equal (mapcar (lambda (f) (substring-no-properties (agent-ui-pie f text))) '(0 0.25 0.5 0.75 1 1.5))
                   '("○ " "◔ " "◑ " "◕ " "● " "● ")))
    (should (eq (get-text-property 0 'face (agent-ui-pie 0.5 text 'agent-ui-success)) 'agent-ui-success))
    (should (string-match-p "<path [^>]*d=\"M 8.00 8.00 L 8.00 1.50 A 6.50 6.50 0 0 1 14.50 8.00 Z\""
                            (agent-ui-test-auc-svg (agent-ui-pie 0.25 gui))))
    (should-not (string-match-p "<path" (agent-ui-test-auc-svg (agent-ui-pie 0 gui))))
    ;; Full: the disc filled over its ring.
    (should (= 2 (with-temp-buffer (insert (agent-ui-test-auc-svg (agent-ui-pie 1 gui))) (how-many "<circle" (point-min) (point-max)))))))

(ert-deftest agent-ui-core/images-without-a-background-of-their-own ()
  "Agent UI's images have no background of their own, whatever gives one
\(solaire-mode's advice on `create-image'): their transparent parts show
what's behind them, a selection too (it had gaps there)."
  (let ((advice (lambda (image) (plist-put (cdr image) :background "#21242b") image))
        (gui (agent-ui-context :width 60 :graphic t :char-width 8 :line-height 16)))
    (advice-add 'create-image :filter-return advice '((name . test-solaire)))
    (unwind-protect
        (progn
          (should (plist-get (cdr (svg-image (svg-create 4 4))) :background))
          (dolist (text (list (agent-ui-pill "bug" gui)
                              (agent-ui-pie 0.5 gui)
                              (agent-ui-render '(:type "chart" :values (1 3 2)) gui)
                              (agent-ui-render '(:type "gauge" :value 40) gui)))
            (let ((image (get-text-property 0 'display text)))
              (should (eq (car image) 'image))
              (should-not (plist-member (cdr image) :background)))))
      (advice-remove 'create-image 'test-solaire))))

(ert-deftest agent-ui-core/the-context-knows-the-font ()
  "The text's font size and ascent, both, if given (a canvas's window says
them); else neither."
  (let ((ctx (agent-ui-context :graphic t :font-size 19 :font-ascent 19)))
    (should (= (plist-get ctx :font-size) 19))
    (should (= (plist-get ctx :font-ascent) 19)))
  (should-not (plist-member (agent-ui-context :graphic t :font-size 19) :font-size))
  (should-not (plist-member (agent-ui-context) :font-ascent)))

;; ====== GLYPHS IN THEIR CELLS ======

(defmacro agent-ui-test-aui--glyphs (glyphs &rest body)
  "BODY as in the GUI, a column 11 pixels wide, glyphs shown as GLYPHS says
\((CHAR WIDTH HEIGHT RAISE): WIDTH pixels at HEIGHT, raised by RAISE),
others a column: the fonts of the user's Emacs (✎ from Arial Unicode MS, ⏵
from STIX Two Math, a line 28 pixels high, beside JetBrains Mono's 25)."
  (declare (indent 1))
  `(cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
             ((symbol-function 'frame-char-width) (lambda (&optional _) 11))
             ((symbol-function 'agent-ui--glyph)
              (lambda (char _face _buffer) (or (alist-get char ,glyphs) '(11)))))
     ,@body))

(defun agent-ui-test-aui--display (text)
  "TEXT's display properties: (POSITION . DISPLAY) for each character with one."
  (cl-loop for i below (length text)
           when (get-text-property i 'display text) collect (cons i it)))

(ert-deftest agent-ui-core/glyphs-in-their-cells ()
  "In the GUI, what follows a glyph from another font, wider or narrower
than its columns, is at its column again (a panel's border, the │ between a
row's children were pixels out of line): the space beside it as much
narrower or wider; one taller than a line drawn smaller (its line was
higher, a gap in the borders on it)."
  (agent-ui-test-aui--glyphs '((?✎ 17) (?⏵ 10) (?✚ 14) (?日 22) (?本 22) (?▶ 7 0.7)
                                (?✓ 11 nil 0.12) (?✉ 13 0.8 0.1))
    ;; Wider (17 in 11): the space after it 5, the two 22, two columns.
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "✎ Add a note"))
                   '((1 space :width (5)))))
    ;; Narrower: the space after it wider.
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "⏵ Answer   ⏵ Cancel"))
                   '((1 space :width (12)) (12 space :width (12)))))
    ;; At a line's end: the space before it.
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "note ✚"))
                   '((4 space :width (8)))))
    ;; No space beside a narrower one: itself padded to its column (its
    ;; own list: `min-width' tells ranges apart by it).
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "a⏵b"))
                   '((1 min-width ((11))))))
    ;; Taller than a line: drawn at the size it fits at, as wide as it is
    ;; then; padded too, with no space beside it.
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "▶ go"))
                   '((0 height 0.7) (1 space :width (15)))))
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "a▶b"))
                   '((1 (height 0.7) (min-width ((11)))))))
    ;; A symbol its font draws lower than the text's: raised; smaller too,
    ;; and wider than its column, the space after it narrower.
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "✓ ok"))
                   '((0 raise 0.12))))
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "✉ 2"))
                   '((0 (height 0.8) (raise 0.1)) (1 space :width (9)))))
    ;; As wide as its columns (a wide character, two): as it is.
    (should-not (agent-ui-test-aui--display (agent-ui-even-glyphs "日本 x")))
    (should-not (agent-ui-test-aui--display (agent-ui-even-glyphs "plain │ ascii")))
    ;; A space showing something else (an image's) is left alone; a glyph
    ;; with a display of its own too.
    (let ((text (concat "✎" (propertize " " 'display '(image :type svg :data "")) "x")))
      (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs text)) '((1 image :type svg :data "")))))
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs (propertize "✎ x" 'display "!")))
                   '((0 . "!") (1 . "!") (2 . "!"))))
    ;; Two on one line, beside each other's space: both counted.
    (should (equal (agent-ui-test-aui--display (agent-ui-even-glyphs "⏵ ⏵"))
                   '((1 space :width (13)))))
    ;; A copy: the text given unchanged; its other properties kept.
    (let* ((text (propertize "✎ x" 'face 'bold))
           (even (agent-ui-even-glyphs text)))
      (should-not (agent-ui-test-aui--display text))
      (should (eq (get-text-property 1 'face even) 'bold))))
  ;; In a terminal a glyph is its cell: the text itself.
  (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) nil)))
    (let ((text "✎ x"))
      (should (eq (agent-ui-even-glyphs text) text)))))

(ert-deftest agent-ui-core/a-glyph-measured-once ()
  "A glyph is measured once a font, with its face (bold may be another
font); again when the default font changes."
  (let ((agent-ui--glyphs (make-hash-table :test #'equal))
        (agent-ui--glyphs-font nil)
        (measured nil)
        (cw 11))
    (cl-letf (((symbol-function 'frame-char-width) (lambda (&optional _) cw))
              ((symbol-function 'face-font) (lambda (&rest _) "JetBrains Mono"))
              ((symbol-function 'agent-ui--glyph-measure)
               (lambda (char face _buffer) (push (list char face) measured) '(17))))
      (should (equal (agent-ui--glyph ?✎ nil nil) '(17)))
      (should (equal (agent-ui--glyph ?✎ nil nil) '(17)))
      (should (equal (agent-ui--glyph ?✎ 'bold nil) '(17)))
      (should (equal (reverse measured) '((?✎ nil) (?✎ bold))))
      (setq cw 12)
      (agent-ui--glyph ?✎ nil nil)
      (should (= (length measured) 3)))))

(ert-deftest agent-ui-core/a-glyph-measured ()
  "A glyph's width measured beside a character of the default font (a
terminal's: its cells), at its own size if no taller than a line."
  (should (equal (agent-ui--glyph-measure ?✎ nil nil) '(1 nil nil)))
  (should (equal (agent-ui--glyph-measure ?日 'bold nil) '(2 nil nil))))

(ert-deftest agent-ui-core/a-symbol-raised-to-the-text-s-middle ()
  "In the GUI, a symbol of another font than the text's sits where its font
puts it: the pixels it's raised by, for its middle to be the text's
capitals' (their ink 0 to 10 over the baseline, middle 5); none for a
symbol of the text's font, a letter, or one drawn to its cell's edges."
  (let ((ink '((?H . (10 . 0))
               ;; A nerd icon's circle: 3 under the baseline to 11 over.
               (#xF05E1 . (11 . 3)) (?⏵ . (8 . -1)) (?✎ . (9 . -1)) (?⬆ . (14 . -4))
               (?▶ . (9 . 0)) (?日 . (11 . 1)) (?│ . (13 . 4)) (?▁ . (0 . 4)) (?⠋ . (9 . -1))))
        (graphic t))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) graphic))
              ;; A font: the text's for H and ▶, another for the rest.
              ((symbol-function 'font-at)
               (lambda (_pos _window string) (if (memq (aref string 0) '(?H ?▶)) 'text 'other)))
              ((symbol-function 'font-get) (lambda (font _key) font))
              ((symbol-function 'font-get-glyphs)
               (lambda (_font _from _to string)
                 (let ((char (aref string 0)))
                   (vector (vector 0 0 char char 8 0 8 (car (alist-get char ink)) (cdr (alist-get char ink)) nil))))))
      (should (= (agent-ui--glyph-offset #xF05E1 nil nil) 1))
      ;; Drawn at 0.7 of its size: its ink 0.7 as far from the baseline.
      (should (= (agent-ui--glyph-offset ?⏵ nil 0.7) 2))
      ;; Higher than the text's: lowered.
      (should (= (agent-ui--glyph-offset ?⬆ nil nil) -4))
      ;; Its middle the capitals' already.
      (should-not (agent-ui--glyph-offset ?✎ nil nil))
      (should-not (agent-ui--glyph-offset ?▶ nil nil))
      (should-not (agent-ui--glyph-offset ?日 nil nil))
      (should-not (agent-ui--glyph-offset ?│ nil nil))
      (should-not (agent-ui--glyph-offset ?▁ nil nil))
      (should-not (agent-ui--glyph-offset ?⠋ nil nil))
      (setq graphic nil)
      (should-not (agent-ui--glyph-offset #xF05E1 nil nil)))))

(ert-deftest agent-ui-core/an-action-s-help-names-its-prompt ()
  "An action's hover: its help and its prompt (what the agent gets); its help
alone where the canvas answers its buttons itself (doom-ht6.124)."
  (let ((action '(:label "Go" :help "Refresh the data" :prompt "Do something else" :submit t)))
    (cl-flet ((hover ()
                (let ((text (agent-ui--actions (list action) 80)))
                  (get-text-property (string-search "Go" text) 'help-echo text))))
      (with-temp-buffer
        (should (string-match-p "Refresh the data.*send \"Do something else\"" (hover)))
        (setq-local agent-ui-answer-function #'ignore)
        (should (equal (hover) "RET: Refresh the data"))))))

;; ====== A TYPE LOADED WHEN FIRST USED ======

(ert-deftest agent-ui-core/a-type-loaded-when-first-used ()
  "A type autoloaded (`agent-ui-autoload-type') is named by
`agent-ui-types' before its file is loaded, its file loaded the first
time it's looked up; undefined, it's forgotten."
  (let* ((dir (agent-ui-test-tmp-file "autoload-type/"))
         (feature (intern (make-temp-name "agent-ui-test-lazy-")))
         (load-path (cons dir load-path))
         (agent-ui--types (make-hash-table :test #'eq))
         (agent-ui--type-features nil))
    (with-temp-file (expand-file-name (format "%s.el" feature) dir)
      (insert ";;; -*- lexical-binding: t -*-\n"
              (prin1-to-string '(agent-ui-define lazy-x "A lazy one."
                                  :text (lambda (_props _ctx) "lazy, drawn")))
              "\n" (prin1-to-string `(provide ',feature)) "\n"))
    (should (eq (agent-ui-autoload-type 'lazy-x feature) 'lazy-x))
    (should (equal (agent-ui-types) '(lazy-x)))
    (should-not (featurep feature))
    (should (string-match-p "lazy, drawn" (agent-ui-render '(:type "lazy-x") (agent-ui-context :width 40))))
    (should (featurep feature))
    (should (equal (agent-ui-types) '(lazy-x)))
    (agent-ui-undefine 'lazy-x)
    (should-not (agent-ui-types))
    (should-not agent-ui--type-features)
    (should (string-match-p "unknown type \"lazy-x\""
                            (agent-ui-error-message
                             (should-error (agent-ui-type "lazy-x") :type 'agent-ui-error))))))

(ert-deftest agent-ui-core/button-icon-from-the-frame-s-font ()
  "A button's icon: in a graphical frame, the first of ▶ and ⏵ its default
font has, ⏵ if it has neither; found once a frame, again when its font
changes.  In a terminal, ⏵.  ⏵ alone was from another font than the label's
in JetBrains Mono (STIX Two Math), which has ▶."
  (let ((agent-ui--button-icon (make-hash-table :test #'eq :weakness 'key))
        (fonts '((jetbrains-mono ?▶ ?⏵) (stix ?⏵) (neither)))
        (font 'jetbrains-mono)
        (graphic t)
        (asked 0)
        (face-attribute (symbol-function 'face-attribute)))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) graphic))
              ((symbol-function 'face-attribute)
               (lambda (face attribute &rest args)
                 (if (and (eq face 'default) (eq attribute :font))
                     font
                   (apply face-attribute face attribute args))))
              ((symbol-function 'fontp) (lambda (object &optional _) (and (assq object fonts) t)))
              ((symbol-function 'font-has-char-p)
               (lambda (font char &optional _)
                 (cl-incf asked)
                 (and (memq char (alist-get font fonts)) t))))
      (should (equal (agent-ui-button-icon) "▶"))
      (should (equal (agent-ui-button-icon) "▶"))
      (should (= asked 1))
      (setq font 'stix)
      (should (equal (agent-ui-button-icon) "⏵"))
      (setq font 'neither)
      (should (equal (agent-ui-button-icon) "⏵"))
      (setq font 'jetbrains-mono graphic nil)
      (should (equal (agent-ui-button-icon) "⏵")))))

(ert-deftest agent-ui-core/button-label-its-icon-not-underlined ()
  "A button's label after its icon: the icon and the space after it in
`agent-ui-action-icon', the action's colour without its underline; the
label in `agent-ui-action', underlined.  Under an icon of another font
than the label's, the underline was thinner."
  (let ((label (agent-ui-button-label "Fix it")))
    (should (equal label "⏵ Fix it"))
    (should (eq (get-text-property 0 'face label) 'agent-ui-action-icon))
    (should (eq (get-text-property 1 'face label) 'agent-ui-action-icon))
    (should (eq (get-text-property 2 'face label) 'agent-ui-action))
    (should (eq (get-text-property 7 'face label) 'agent-ui-action)))
  ;; The action's colour (its face's, inherited), its underline not.
  (should (eq (face-attribute 'agent-ui-action-icon :inherit) 'agent-ui-action))
  (should (face-attribute 'agent-ui-action :underline nil t))
  (should-not (face-attribute 'agent-ui-action-icon :underline nil t)))

(ert-deftest agent-ui-core/button-label-in-a-face-of-its-own ()
  "A button's label in a face of its own (a risky confirm's, in
`agent-ui-error'): the label in it, the icon in it too, not underlined."
  (let ((label (agent-ui-button-label "Delete" 'agent-ui-error)))
    (should (equal label "⏵ Delete"))
    (should (equal (get-text-property 0 'face label) '((:underline nil) agent-ui-error)))
    (should (equal (get-text-property 1 'face label) '((:underline nil) agent-ui-error)))
    (should (eq (get-text-property 2 'face label) 'agent-ui-error))
    (should (eq (get-text-property 7 'face label) 'agent-ui-error))))

;;; agent-ui-core-tests.el ends here
