;;; agent-ui-handler-tests.el --- Tests for Agent UI: handlers  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-handler.el: the Emacs Lisp functions sliders and actions call.
;; Defined, named (never code); a slider's paced, its last value reaching it;
;; an action's with its value; nothing sent to the chat; what's missing,
;; failed or slow said on the component, never saved with it.

;;; Code:

(require 'agent-ui-components-test-helper)
(require 'agent-ui-handler)

(defmacro agent-ui-test-ha (&rest body)
  "BODY in a canvas of its own, `canvas', current.
No handler defined but its own; `calls' what the handler knot was called
with, (VALUE . COMPONENT) each, the latest first; `sent' what was sent."
  (declare (indent 0))
  `(agent-ui-test-aue-canvas
     (let* ((agent-ui-handler--registry (make-hash-table :test #'equal))
            (calls nil) (sent nil)
            (agent-ui-action-function (lambda (&rest args) (push args sent))))
       (agent-ui-define-handler knot "Spin of the knot."
         (lambda (value component) (push (cons value component) calls)))
       (with-current-buffer canvas
         ,@body))))

(defun agent-ui-test-ha-move (&optional id)
  "Move the slider ID's (default \"s\") knob a step right."
  (agent-ui--flush)
  (goto-char (agent-ui--component-start (current-buffer) (or id "s")))
  (search-forward "●")
  (agent-ui-slider-right))

(defun agent-ui-test-ha-text ()
  "The current canvas's text, drawn now."
  (agent-ui--flush)
  (buffer-substring-no-properties (point-min) (point-max)))

(defconst agent-ui-test-ha-slider
  '(:id "s" :type "slider" :label "Spin" :min 0 :max 100 :value 5 :handler "knot"))

;; ====== DEFINING ONE ======

(ert-deftest agent-ui-handler/defined ()
  "Defined, again (replaced), undefined; a wrong name, no doc, no function
refused."
  (agent-ui-test-ha
    (should (agent-ui-handler-p 'knot))
    (should (eq (agent-ui-define-handler knot "Another." #'ignore) 'knot))
    (should (eq (cdr (agent-ui-handler--find "knot")) #'ignore))
    (agent-ui-undefine-handler 'knot)
    (should-not (agent-ui-handler-p 'knot))
    (should (string-match-p "a handler's name is a symbol"
                            (agent-ui-error-message
                             (should-error (agent-ui--register-handler 'Knot "K." #'ignore) :type 'agent-ui-error))))
    (should-error (agent-ui--register-handler 'k nil #'ignore) :type 'agent-ui-error)
    (should-error (agent-ui--register-handler 'k "K." 3) :type 'agent-ui-error)))

(ert-deftest agent-ui-handler/defined-by-a-compiled-file ()
  "A compiled file defining one (an init file, a package) loads, and defines
it: its macro expanded already, agent-ui-handler.el isn't loaded before.  In
a fresh Emacs, as it's loaded here."
  (let* ((dir (make-temp-file (agent-ui-test-tmp-file "handler-") t))
         (file (expand-file-name "init.el" dir))
         (byte-compile-verbose nil)
         (inhibit-message t))
    (unwind-protect
        (progn
          (with-temp-file file
            (insert ";;; -*- lexical-binding: t; -*-\n(require 'agent-ui)\n"
                    "(agent-ui-define-handler knot \"Spin of the knot.\" (lambda (value _component) value))\n"))
          (should (eq (byte-compile-file file) t))
          (should (equal (agent-ui-test-fresh
                          `(let ((before (featurep 'agent-ui-handler)))
                             (load ,(concat file "c") nil t t)
                             (list before (agent-ui-handler-p 'knot))))
                         '(nil t))))
      (delete-directory dir t))))

(ert-deftest agent-ui-handler/a-name-never-code ()
  "A handler that isn't a name is refused, on a slider, an action, and an
action of a panel's child."
  (dolist (wrong '("" "Knot" "(delete-file)" "a b" "knot\n" ("lambda" nil) (:a 1) 3 t))
    (should (string-match-p "slider: handler "
                            (agent-ui-test-aue-error (append (list :handler wrong) agent-ui-test-ha-slider))))
    (should (string-match-p "action 1's handler is a handler's name (a-z, 0-9 and -), never code"
                            (agent-ui-error-message
                             (should-error (agent-ui-check-actions (list (list :label "a" :handler wrong)))
                                           :type 'agent-ui-error))))
    (agent-ui-test-aue-canvas
      (should (string-match-p "panel: child t: actions: action 1's handler"
                              (agent-ui-error-message
                               (should-error
                                (agent-ui-show `(:id "p" :type "panel"
                                                 :children ((:id "t" :type "text" :text "x"
                                                             :actions ((:label "a" :handler ,wrong))))))
                                :type 'agent-ui-error)))))))

(ert-deftest agent-ui-handler/wrong-actions ()
  "Prompt and handler, submit with a handler, a value without one; either in
a table's row actions or its row-open."
  (cl-flet ((wrong (action) (agent-ui-error-message
                             (should-error (agent-ui-check-actions (list action)) :type 'agent-ui-error))))
    (should (string-match-p "action 1 has both handler and prompt" (wrong '(:label "a" :prompt "p" :handler "k"))))
    (should (string-match-p "action 1 has both handler and submit" (wrong '(:label "a" :handler "k" :submit t))))
    (should (string-match-p "action 1 has a value without a handler" (wrong '(:label "a" :prompt "p" :value 1))))
    (should (string-match-p "action 1's label must be text" (wrong '(:handler "k"))))
    (should (string-match-p "action 1's help must be text" (wrong '(:label "a" :handler "k" :help 1)))))
  (should (agent-ui-check-actions '((:label "a" :handler "k" :value (1 2) :help "h") (:label "b" :handler "k"))))
  (dolist (extra '((:handler "k") (:prompt "p" :value 1)))
    (should (string-match-p "table: row-actions: action 1 has \"\\(handler\\|value\\)\": it has label, prompt, submit, help"
                            (agent-ui-test-aue-error
                             `(:type "table" :columns ("A") :row-actions ((:label "a" ,@extra))))))
    (should (string-match-p "table: row-open: .*has \"\\(handler\\|value\\)\""
                            (agent-ui-test-aue-error `(:type "table" :columns ("A") :row-open ,extra))))))

;; ====== A SLIDER ======

(ert-deftest agent-ui-handler/a-slider-calls-it ()
  "Moved: called with the new value and the component as it is now, nothing
sent; no Set, not a question, never locked.  An update calls nothing."
  (agent-ui-test-ha
    (agent-ui-show (append '(:answered "5") agent-ui-test-ha-slider))
    (should-not (string-search "⏵ Set" (agent-ui-test-ha-text)))
    (should-not (string-search "✓" (agent-ui-test-ha-text)))
    (should-not (agent-ui-canvas-asks-p canvas))
    (should-not (agent-ui-ask-question-p agent-ui-test-ha-slider))
    (agent-ui-test-ha-move)
    (should (equal (mapcar #'car calls) '(6)))
    (should (equal (plist-get (cdar calls) :id) "s"))
    (should (equal (plist-get (cdar calls) :value) 6))
    (agent-ui-update "s" '(:value 50))
    (agent-ui-test-sleep 0.3)
    (should (= (length calls) 1))
    (should-not sent)))

(ert-deftest agent-ui-handler/a-slider-in-a-panel-and-a-section ()
  "A panel's child and a section's component: each the one it's given, their
notices under them."
  (agent-ui-test-ha
    (agent-ui-show `(:id "p" :type "panel" :children (,agent-ui-test-ha-slider (:type "text" :text "after"))))
    (agent-ui-section canvas "sec")
    (agent-ui-show '(:id "s2" :type "slider" :min 0 :max 9 :value 1 :handler "knot") :canvas canvas :section "sec")
    (agent-ui-test-ha-move "s")
    (agent-ui-test-ha-move "sec/s2")
    (should (equal (mapcar #'car calls) '(2 6)))
    (should (equal (mapcar (lambda (call) (plist-get (cdr call) :id)) calls) '("s2" "s")))
    (agent-ui-define-handler knot "Fails." (lambda (_v _c) (error "Boom")))
    (agent-ui-test-sleep 0.3)
    (agent-ui-test-ha-move "s")
    (should (string-match-p "⚠ Handler knot failed: Boom\\(.\\|\n\\)*after" (agent-ui-test-ha-text)))
    (should-not (string-match-p "failed: Boom\\(.\\|\n\\)*failed: Boom" (agent-ui-test-ha-text)))
    (agent-ui-test-ha-move "sec/s2")
    (should (string-match-p "failed: Boom\\(.\\|\n\\)*failed: Boom" (agent-ui-test-ha-text)))))

(ert-deftest agent-ui-handler/paced ()
  "The first move at once; the next ones at most one in 0.25 s, counted from
the last call's end, the last value always reaching it."
  (agent-ui-test-ha
    (let ((times nil))
      (agent-ui-define-handler knot "Timed."
        (lambda (value _component) (push (float-time) times) (push value calls)))
      (agent-ui-show agent-ui-test-ha-slider)
      (agent-ui-test-ha-move)
      (should (equal calls '(6)))
      (let ((end (+ (float-time) 0.6)))
        (while (< (float-time) end)
          (agent-ui-test-ha-move)
          (agent-ui-test-sleep 0.02)))
      (let ((last (plist-get (agent-ui-get "s") :value)))
        (agent-ui-test-wait-for (lambda () (equal (car calls) last)))
        (agent-ui-test-sleep 0.3)
        (should (equal (car calls) last)))
      (should (<= 3 (length calls) 5))
      (cl-loop for (later earlier) on times while earlier
               do (should (>= (- later earlier) 0.249))))))

(ert-deftest agent-ui-handler/gone-nothing-called ()
  "Removed, or its canvas closed, a waiting call is off; a slider given
another handler meanwhile: not the one before."
  (agent-ui-test-ha
    (agent-ui-show agent-ui-test-ha-slider)
    (agent-ui-show `(:id "p" :type "panel" :children ((:id "c" :type "slider" :min 0 :max 9 :handler "knot"))))
    (dolist (id '("s" "c"))
      (agent-ui-test-ha-move id)
      (agent-ui-test-ha-move id)
      (agent-ui-remove id))
    (should (= (length calls) 2))
    (agent-ui-show agent-ui-test-ha-slider)
    (agent-ui-test-ha-move)
    (agent-ui-test-ha-move)
    (agent-ui-update "s" '(:handler "other"))
    (should (= (length calls) 3))
    (agent-ui-show (append '(:id "k") agent-ui-test-ha-slider))
    (agent-ui-test-ha-move "k")
    (agent-ui-test-ha-move "k")
    (let ((timers (mapcar #'agent-ui-handler--timer (hash-table-values agent-ui-handler--states))))
      (should (seq-some #'timerp timers))
      (kill-buffer canvas)
      (should-not (seq-intersection timers timer-list #'eq)))
    (agent-ui-test-sleep 0.3)
    (should (= (length calls) 4))
    (should-not sent)))

(ert-deftest agent-ui-handler/moved-while-it-runs ()
  "A handler letting timers in, its slider moved meanwhile: not called inside
itself, the last value after."
  (agent-ui-test-ha
    (let ((inside 0) (deepest 0))
      (agent-ui-define-handler knot "Waits."
        (lambda (value _component)
          (setq deepest (max deepest (cl-incf inside)))
          (push value calls)
          (when (= value 6)
            (agent-ui-handler-move "knot" 7 "s")
            (agent-ui-handler-move "knot" 8 "s"))
          (cl-decf inside)))
      (agent-ui-show agent-ui-test-ha-slider)
      (agent-ui-test-ha-move)
      (should (equal calls '(6)))
      (agent-ui-test-wait-for (lambda () (cdr calls)))
      (should (equal calls '(8 6)))
      (should (= deepest 1)))))

;; ====== AN ACTION ======

(ert-deftest agent-ui-handler/an-action-calls-it ()
  "With its value (any), or nil; nothing sent; each press a call.  Hovered,
the handler, its value, what it does, after its own help."
  (agent-ui-test-ha
    (agent-ui-show '(:id "t" :type "text" :text "x"
                     :actions ((:label "Reset" :handler "knot" :value 0)
                               (:label "Set" :handler "knot" :value (1 (:a "b")) :help "Set it")
                               (:label "Off" :handler "knot" :value :false)
                               (:label "Bare" :handler "knot")
                               (:label "Ask" :prompt "ask"))))
    (agent-ui-test-aue-press "⏵ Reset")
    (agent-ui-test-aue-press "⏵ Reset")
    (agent-ui-test-aue-press "⏵ Set")
    (agent-ui-test-aue-press "⏵ Off")
    (agent-ui-test-aue-press "⏵ Bare")
    (should (equal (mapcar #'car calls) '(nil :false (1 (:a "b")) 0 0)))
    (should (equal (plist-get (cdar calls) :id) "t"))
    (should-not sent)
    (cl-flet ((hover (label)
                (goto-char (point-min))
                (search-forward (concat "⏵ " label))
                (get-text-property (1- (point)) 'help-echo)))
      (should (equal (hover "Reset") "RET: call the handler knot with 0 (Spin of the knot.)"))
      (should (string-prefix-p "RET: Set it: call the handler knot with " (hover "Set")))
      (should (equal (hover "Bare") "RET: call the handler knot (Spin of the knot.)")))
    (agent-ui-test-aue-press "⏵ Ask")
    (should (equal sent '(("ask" nil))))))

(ert-deftest agent-ui-handler/pressed-after-a-move ()
  "A button pressed while the slider's value waits: that value first, then the
button's, not undone by it after."
  (agent-ui-test-ha
    (agent-ui-show (append '(:actions ((:label "Reset" :handler "knot" :value 0))) agent-ui-test-ha-slider))
    (agent-ui-test-ha-move)
    (agent-ui-test-ha-move)
    (agent-ui-test-aue-press "⏵ Reset")
    (should (equal (mapcar #'car calls) '(0 7 6)))
    (agent-ui-test-sleep 0.3)
    (should (equal (mapcar #'car calls) '(0 7 6)))))

;; ====== WHAT'S WRONG, SAID ======

(ert-deftest agent-ui-handler/a-missing-one-said ()
  "Not defined: shown with a warning (a snapshot of it too); defined: the
notice goes, alone and in a panel; undefined: back."
  (agent-ui-test-ha
    (agent-ui-show '(:id "a" :type "text" :text "x" :actions ((:label "Go" :handler "later") (:label "Go 2" :handler "later"))))
    (agent-ui-show '(:id "p" :type "panel" :children ((:id "c" :type "slider" :min 0 :max 9 :handler "later"))))
    (let ((count (lambda () (cl-count-if (lambda (line) (string-search "⚠ Handler later isn't defined" line))
                                         (split-string (agent-ui-test-ha-text) "\n")))))
      (should (= (funcall count) 2))
      (should (string-search "⚠ Handler later isn't defined"
                             (agent-ui-render (agent-ui-get "a") (agent-ui-context :still t))))
      (agent-ui-test-aue-press "⏵ Go")
      (agent-ui-test-ha-move "c")
      (should-not sent)
      (agent-ui-define-handler later "Later." (lambda (value _c) (push value calls)))
      (should (= (funcall count) 0))
      (agent-ui-test-aue-press "⏵ Go 2")
      (should (equal calls '(nil)))
      (agent-ui-undefine-handler 'later)
      (should (= (funcall count) 2)))))

(ert-deftest agent-ui-handler/a-failing-one-said ()
  "Its error on the component, the canvas going on, until the next good call;
not in the component's properties.  Left by C-g: said too."
  (agent-ui-test-ha
    (let ((fail "Boom\n\n at line 3"))
      (agent-ui-define-handler knot "Fails."
        (lambda (value _component)
          (push value calls)
          (pcase fail ('quit (signal 'quit nil)) ((pred stringp) (error "%s" fail)))))
      (agent-ui-show '(:id "t" :type "text" :text "x" :actions ((:label "Go" :handler "knot") (:label "Ask" :prompt "ask"))))
      (agent-ui-test-aue-press "⏵ Go")
      (should (string-search "⚠ Handler knot failed: Boom at line 3" (agent-ui-test-ha-text)))
      (should (equal (agent-ui-get "t")
                     '(:id "t" :type "text" :text "x" :actions ((:label "Go" :handler "knot") (:label "Ask" :prompt "ask")))))
      (agent-ui-update "t" '(:text "y"))
      (agent-ui-test-aue-press "⏵ Ask")
      (should sent)
      (should (string-search "failed: Boom" (agent-ui-test-ha-text)))
      (setq fail nil)
      (agent-ui-test-aue-press "⏵ Go")
      (should-not (string-search "⚠" (agent-ui-test-ha-text)))
      (setq fail 'quit)
      (should (condition-case nil (progn (agent-ui-test-aue-press "⏵ Go") nil) (quit t)))
      (should (string-search "⚠ Handler knot failed: quit" (agent-ui-test-ha-text)))
      (should (= (length calls) 3)))))

(ert-deftest agent-ui-handler/a-slow-one-said ()
  "Over its limit: how long it took, on the component; the slider's next call
waits at least that long; gone after a quick one."
  (agent-ui-test-ha
    (let ((agent-ui-handler-slow 0.05) (agent-ui-handler-pace 0.02) (ended nil) (started nil) (wait 0.3))
      (agent-ui-define-handler knot "Slow."
        (lambda (value _component)
          (push value calls) (push (float-time) started)
          (sleep-for wait)
          (push (float-time) ended)))
      (agent-ui-show agent-ui-test-ha-slider)
      (agent-ui-test-ha-move)
      (should (string-match-p "⚠ Handler knot took 0\\.[34][0-9] s, Emacs frozen" (agent-ui-test-ha-text)))
      (setq wait 0)
      (agent-ui-test-ha-move)
      (should (equal calls '(6)))
      (agent-ui-test-wait-for (lambda () (cdr calls)))
      (should (>= (- (car started) (cadr ended)) 0.299))
      (should-not (string-search "⚠" (agent-ui-test-ha-text))))))

(ert-deftest agent-ui-handler/its-notice-under-an-appended-log ()
  "Lines appended to a log with a notice go over it, its buttons too."
  (agent-ui-test-ha
    (agent-ui-show '(:id "l" :type "log" :lines ("one") :actions ((:label "Go" :handler "nope"))))
    (agent-ui--flush)
    (agent-ui-append "l" '(:lines ("two")))
    (should (string-match-p "one\ntwo\n\\(.*\n\\)*⏵ Go\n⚠ Handler nope isn't defined" (agent-ui-test-ha-text)))))

(ert-deftest agent-ui-handler/the-handler-changes-its-canvas ()
  "A handler that removes its component, or kills its canvas: no error."
  (agent-ui-test-ha
    (agent-ui-define-handler knot "Removes." (lambda (_v component) (agent-ui-remove (plist-get component :id))))
    (agent-ui-show '(:id "t" :type "text" :text "x" :actions ((:label "Go" :handler "knot"))))
    (agent-ui-test-aue-press "⏵ Go")
    (should-error (agent-ui-get "t") :type 'agent-ui-error)
    (agent-ui-define-handler knot "Kills." (lambda (_v _c) (kill-buffer canvas)))
    (agent-ui-show agent-ui-test-ha-slider)
    (agent-ui-test-ha-move)
    (should-not (buffer-live-p canvas))))

;;; agent-ui-handler-tests.el ends here
