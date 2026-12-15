;;; agent-ui-canvas-tests.el --- Tests for Agent UI: canvas  -*- lexical-binding: t; -*-

;;; Commentary:

;; agent-ui-canvas.el: Agent UI's canvas. Components shown, replaced,
;; updated (redrawn together, later), appended to, removed; the canvas shown
;; when a component is added, at its window's width; animations' timer; errors.
;; Types of the tests' own; each test's canvas killed after it.

;;; Code:

(require 'agent-ui-test-helper)

;; face-remap.el's (text-scale-mode), not loaded to compile these.
(defvar text-scale-mode-hook)

;; ====== HELPERS ======

(defvar agent-ui-test-auc-draws 0 "How many times a `meter' was drawn.")
(defvar agent-ui-test-auc-displayed nil "The canvases `agent-ui-display-function' was given.")

(defmacro agent-ui-test-auc (&rest body)
  "BODY with a canvas of its own, `canvas' (killed after), and only the
tests' types: meter (VALUE/MAX), spinner (animated), broken (fails)."
  (declare (indent 0))
  `(let ((agent-ui--types (make-hash-table :test #'eq))
         (agent-ui--animating nil)
         (agent-ui--clock nil)
         (agent-ui-default-canvas (make-temp-name "test-"))
         (agent-ui-display-function (lambda (b) (push b agent-ui-test-auc-displayed)))
         (agent-ui-test-auc-draws 0)
         (agent-ui-test-auc-displayed nil))
     (agent-ui-define meter "VALUE of MAX."
       :props ((value number "Done" :default 0)
               (max number "Total" :default 10)
               (marks list "Marks")
               (wide boolean "Its width shown"))
       :text (lambda (props ctx)
               (cl-incf agent-ui-test-auc-draws)
               (format "%s/%s%s%s" (plist-get props :value) (plist-get props :max)
                       (if (plist-get props :marks)
                           (concat " " (string-join (plist-get props :marks) ","))
                         "")
                       (if (plist-get props :wide) (format " w%s" (plist-get ctx :width)) ""))))
     (agent-ui-define spinner "Spins." :animated t
       :text (lambda (_props ctx) (format "spin %d" (plist-get ctx :tick))))
     (agent-ui-define broken "Fails." :text (lambda (_p _c) (error "Boom")))
     (let ((canvas (agent-ui-canvas)))
       (unwind-protect (progn ,@body)
         (kill-buffer canvas)))))

(defun agent-ui-test-auc-text (&optional canvas)
  "CANVAS's text under its top line (an empty line of its own: checked)."
  (with-current-buffer (or canvas (agent-ui-canvas))
    (should (eql (char-after (point-min)) ?\n))
    (buffer-substring-no-properties (1+ (point-min)) (point-max))))

(defun agent-ui-test-auc-flush ()
  (with-current-buffer (agent-ui-canvas) (agent-ui--flush)))

(defun agent-ui-test-auc-message (fn &rest args)
  (agent-ui-error-message (should-error (apply fn args) :type 'agent-ui-error)))

;; ====== THE CANVAS ======

(ert-deftest agent-ui-canvas/cleared-in-its-selected-window-it-alone ()
  "A canvas cleared in its window, selected (its pane, made for it, closing
as it's emptied: the window selected next another buffer's, a session's):
the canvas alone erased, the other buffer left as it was, its read-only
text too (it was erased whole: the clear's erase went on in the buffer
current after the window closed)."
  (agent-ui-test-auc
    (let ((session (get-buffer-create "*test-auc-session*")))
      (unwind-protect
          (progn
            (with-current-buffer session
              (let ((inhibit-read-only t)) (erase-buffer))
              (insert (propertize "The conversation so far.\nClaude> " 'read-only t)))
            (save-window-excursion
              (delete-other-windows)
              (switch-to-buffer session)
              (let ((window (split-window-right)))
                (set-window-buffer window canvas)
                (set-window-prev-buffers window nil)
                (set-window-parameter window 'quit-restore (list 'window 'window (selected-window) canvas))
                (select-window window)
                (agent-ui-show '(:id "a" :type "meter" :value 1))
                (agent-ui-show '(:id "b" :type "meter" :value 2))
                (agent-ui-clear :canvas canvas)
                (should-not (window-live-p window))
                (should (equal (with-current-buffer session (buffer-substring-no-properties (point-min) (point-max)))
                               "The conversation so far.\nClaude> "))
                (should (equal (agent-ui-test-auc-text canvas) "")))))
        (kill-buffer session)))))

(ert-deftest agent-ui-canvas/settings ()
  (should (= (default-value 'agent-ui-redraw-delay) 0.1))
  (should (= (default-value 'agent-ui-max-components) 100))
  (should (equal (default-value 'agent-ui-default-canvas) "default"))
  ;; By default, a session's canvases in its session's pane
  ;; (agent-ui-pane.el, agent-ui-pane-tests.el).
  (should (eq (eval (car (get 'agent-ui-display-function 'standard-value)) t) #'agent-ui-pane-display)))


(ert-deftest agent-ui-canvas/a-top-line-of-its-own ()
  "A canvas starts with an empty line of its own, the cursor on it: its first
component (an image, say: a box cursor frames it whole) under it. Its components
shown, replaced, removed, the canvas cleared: the line stays, the cursor on
it. It alone is nothing shown (`agent-ui-canvas-shows-p')."
  (agent-ui-test-auc
    (with-current-buffer canvas
      (should (equal (buffer-string) "\n"))
      (should (= (point) 1))
      (should-not (agent-ui-canvas-shows-p canvas))
      (agent-ui-show '(:id "a" :type "meter" :value 1))
      (should (agent-ui-canvas-shows-p canvas))
      (should (equal (buffer-substring-no-properties 1 2) "\n"))
      (should-not (get-text-property 1 'agent-ui-id))
      (should (equal (get-text-property 2 'agent-ui-id) "a"))
      (should (= (point) 1))
      (agent-ui-show '(:id "a" :type "meter" :value 2))
      (agent-ui-update "a" '(:value 3))
      (agent-ui--flush)
      (should (equal (buffer-string) "\n3/10\n\n"))
      (should (= (point) 1))
      (agent-ui-remove "a")
      (should (equal (buffer-string) "\n"))
      (should-not (agent-ui-canvas-shows-p canvas))
      (agent-ui-show '(:id "b" :type "meter"))
      (goto-char (point-max))
      (let ((agent-ui-close-emptied-functions nil))
        (agent-ui-clear))
      (should (equal (buffer-string) "\n"))
      (should (= (point) 1)))
    (with-temp-buffer
      (insert "text")
      (should-not (agent-ui-canvas-shows-p (current-buffer))))))

;; Only showing a component makes a canvas: looking at one doesn't.
(ert-deftest agent-ui-canvas/made-by-showing-only ()
  (agent-ui-test-auc
    (let ((name (make-temp-name "unmade-")))
      (should-not (agent-ui-components :canvas name))
      (should-not (agent-ui-clear :canvas name))
      (dolist (call (list (lambda () (agent-ui-get "a" :canvas name))
                          (lambda () (agent-ui-update "a" '(:value 1) :canvas name))
                          (lambda () (agent-ui-append "a" '(:marks ("x")) :canvas name))
                          (lambda () (agent-ui-remove "a" :canvas name))))
        (should (equal (agent-ui-error-message (should-error (funcall call) :type 'agent-ui-error))
                       (format "canvas %s has no components yet" name))))
      (should-not (get-buffer (agent-ui-canvas-buffer-name name)))
      (agent-ui-show '(:id "a" :type "meter") :canvas name)
      (let ((made (get-buffer (agent-ui-canvas-buffer-name name))))
        (should made)
        (kill-buffer made)))))

;; ====== SHOWING ======

(ert-deftest agent-ui-canvas/components-shown-in-order ()
  (agent-ui-test-auc
    (should (equal (agent-ui-show '(:id "a" :type "meter" :value 1)) "a"))
    (should (equal (agent-ui-show '(:id "b" :type meter :value 2 :title "B")) "b"))
    ;; Drawn at once, a blank line after each.
    (should (equal (agent-ui-test-auc-text) "1/10\n\nB\n2/10\n\n"))
    (should (equal (agent-ui-components) '((:id "a" :type "meter") (:id "b" :type "meter"))))
    ;; Each component's text knows its id (under the canvas's top line, no
    ;; component's).
    (with-current-buffer canvas
      (should-not (get-text-property 1 'agent-ui-id))
      (should (equal (get-text-property 2 'agent-ui-id) "a"))
      (should (equal (get-text-property 8 'agent-ui-id) "b")))
    ;; Its type a string, as JSON's.
    (should (equal (agent-ui-get "b") '(:id "b" :type "meter" :value 2 :title "B")))))

(ert-deftest agent-ui-canvas/shown-again-replaced-in-place ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter" :value 1))
    (agent-ui-show '(:id "b" :type "meter" :value 2))
    ;; All of it replaced (no :max: its default), in its place, drawn soon.
    (agent-ui-show '(:id "a" :type "spinner"))
    (agent-ui-test-auc-flush)
    (should (equal (agent-ui-test-auc-text) "spin 0\n\n2/10\n\n"))
    (should (equal (mapcar (lambda (e) (plist-get e :id)) (agent-ui-components)) '("a" "b")))))

(ert-deftest agent-ui-canvas/an-id-made ()
  (agent-ui-test-auc
    (should (equal (agent-ui-show '(:type "meter")) "meter-1"))
    (should (equal (agent-ui-show '(:type "meter")) "meter-2"))
    ;; One the agent chose is skipped.
    (agent-ui-show '(:id "meter-3" :type "meter"))
    (should (equal (agent-ui-show '(:type "meter")) "meter-4"))
    (should (string-match-p "an id is letters"
                            (agent-ui-test-auc-message #'agent-ui-show '(:id "a b" :type "meter"))))
    (should (string-match-p "an id is letters"
                            (agent-ui-test-auc-message #'agent-ui-show '(:id 3 :type "meter"))))))

(ert-deftest agent-ui-canvas/a-wrong-component-refused ()
  (agent-ui-test-auc
    (should (string-match-p "unknown property \"total\""
                            (agent-ui-test-auc-message #'agent-ui-show '(:id "a" :type "meter" :total 3))))
    (should (string-match-p "unknown type"
                            (agent-ui-test-auc-message #'agent-ui-show '(:id "a" :type "metre"))))
    (should (string-match-p "a title is text"
                            (agent-ui-test-auc-message #'agent-ui-show '(:id "a" :type "meter" :title 3))))
    ;; Nothing added, nothing shown.
    (should-not (agent-ui-components))
    (should (equal (agent-ui-test-auc-text) ""))
    (should-not agent-ui-test-auc-displayed)))

(ert-deftest agent-ui-canvas/a-failing-drawing-in-its-place ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "broken"))
    (agent-ui-show '(:id "b" :type "meter"))
    (should (equal (agent-ui-test-auc-text) "⚠ Boom\n\n0/10\n\n"))))

(ert-deftest agent-ui-canvas/at-most-so-many ()
  (agent-ui-test-auc
    (let ((agent-ui-max-components 2))
      (agent-ui-show '(:type "meter"))
      (agent-ui-show '(:id "b" :type "meter"))
      (should (string-match-p "the most it holds"
                              (agent-ui-test-auc-message #'agent-ui-show '(:type "meter"))))
      ;; One shown again is no more.
      (should (agent-ui-show '(:id "b" :type "meter"))))))

;; ====== SHOWN IN A WINDOW ======

(ert-deftest agent-ui-canvas/shown-when-an-component-is-added ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter"))
    (should (equal agent-ui-test-auc-displayed (list canvas)))
    ;; Updates, a component shown again: not shown again.
    (agent-ui-update "a" '(:value 3))
    (agent-ui-show '(:id "a" :type "meter"))
    (should (= (length agent-ui-test-auc-displayed) 1))
    ;; Hidden, then a new component: shown again.
    (agent-ui-show '(:id "b" :type "meter"))
    (should (= (length agent-ui-test-auc-displayed) 2))
    ;; In a window already: not.
    (save-window-excursion
      (switch-to-buffer canvas)
      (agent-ui-show '(:id "c" :type "meter"))
      (should (= (length agent-ui-test-auc-displayed) 2)))))

(ert-deftest agent-ui-canvas/shown-by-the-display-function-that-takes-it ()
  "Packages' display functions (`agent-ui-display-functions'), each added
again and again (as it loads, as it starts an agent), each tried once, in
turn: the first that takes a canvas shows it (or keeps it out of windows),
the others go on to `agent-ui-display-function'.  None wraps another's: two
packages each wrapping whatever was there wrapped each other, and no
canvas opened (Lisp nesting exceeds `max-lisp-eval-depth').  The display
function bound to `ignore' around a change: none of them tried."
  (agent-ui-test-auc
    (let* ((tried nil)
           (taker nil)
           (agent-ui-display-functions nil)
           (workflow (lambda (_canvas) (push 'workflow tried) (eq taker 'workflow)))
           (workspace (lambda (_canvas) (push 'workspace tried) (eq taker 'workspace))))
      (dolist (function (list workspace workflow workspace workflow))
        (add-hook 'agent-ui-display-functions function))
      ;; Neither takes it: Agent UI's display function.
      (agent-ui-show '(:id "a" :type "meter"))
      (should (equal (reverse tried) '(workflow workspace)))
      (should (equal agent-ui-test-auc-displayed (list canvas)))
      ;; The second takes it: the display function not called.
      (setq tried nil taker 'workspace)
      (agent-ui-show '(:id "b" :type "meter"))
      (should (equal (reverse tried) '(workflow workspace)))
      (should (equal agent-ui-test-auc-displayed (list canvas)))
      ;; The first takes it: the second not tried.
      (setq tried nil taker 'workflow)
      (agent-ui-show '(:id "c" :type "meter"))
      (should (equal tried '(workflow)))
      ;; Shown but not to be seen.
      (setq tried nil taker nil)
      (let ((agent-ui-display-function #'ignore))
        (agent-ui-show '(:id "d" :type "meter")))
      (should-not tried)
      (should (equal agent-ui-test-auc-displayed (list canvas)))
      ;; Called as Agent UI calls them, by the packages too.
      (agent-ui-display canvas)
      (should (equal (reverse tried) '(workflow workspace)))
      (should (equal agent-ui-test-auc-displayed (list canvas canvas))))))

(ert-deftest agent-ui-canvas/shown-without-the-focus ()
  (agent-ui-test-auc
    (let ((agent-ui-display-function #'agent-ui-display-canvas))
      (save-window-excursion
        (delete-other-windows)
        (let ((before (selected-window)))
          (agent-ui-show '(:id "a" :type "meter"))
          (should (eq (selected-window) before))
          (should (get-buffer-window canvas)))))))

(defun agent-ui-test-auc-settle ()
  "Timers due now run, 0.1 s at least: `agent-ui-test-timers-run'."
  (agent-ui-test-timers-run 0.1))

(ert-deftest agent-ui-canvas/shown-once-the-minibuffer-closes ()
  "A component shown while the minibuffer is open: drawn, its canvas shown
once it's closed (opened then, it took another pane's place: tiling steps
aside while it's open); not if it's in a window by then, or gone. Another
minibuffer still open (one opened from it): once that one's closed."
  (agent-ui-test-auc
    (let ((open t))
      (cl-letf (((symbol-function 'active-minibuffer-window)
                 (lambda () (and open (minibuffer-window)))))
        (unwind-protect
            (progn
              (agent-ui-show '(:id "a" :type "meter"))
              (should (equal (agent-ui-test-auc-text) "0/10\n\n"))
              (should-not agent-ui-test-auc-displayed)
              (should (memq #'agent-ui--minibuffer-exit-h minibuffer-exit-hook))
              ;; Its exit hook runs while it's still open: just after.
              (run-hooks 'minibuffer-exit-hook)
              (setq open nil)
              (should-not agent-ui-test-auc-displayed)
              (agent-ui-test-auc-settle)
              (should (equal agent-ui-test-auc-displayed (list canvas)))
              (should-not (memq #'agent-ui--minibuffer-exit-h minibuffer-exit-hook))
              ;; Still open after its exit (another one): waiting again.
              (setq open t agent-ui-test-auc-displayed nil)
              (agent-ui-show '(:id "b" :type "meter"))
              (run-hooks 'minibuffer-exit-hook)
              (agent-ui-test-auc-settle)
              (should-not agent-ui-test-auc-displayed)
              (setq open nil)
              (run-hooks 'minibuffer-exit-hook)
              (agent-ui-test-auc-settle)
              (should (equal agent-ui-test-auc-displayed (list canvas)))
              ;; In a window by then: not shown again; gone: not either.
              (setq open t agent-ui-test-auc-displayed nil)
              (agent-ui-show '(:id "c" :type "meter"))
              (save-window-excursion
                (switch-to-buffer canvas)
                (setq open nil)
                (run-hooks 'minibuffer-exit-hook)
                (agent-ui-test-auc-settle))
              (should-not agent-ui-test-auc-displayed)
              (let ((other (agent-ui-canvas "test-gone")))
                (setq open t)
                (agent-ui-show '(:id "d" :type "meter") :canvas other)
                (kill-buffer other)
                (setq open nil)
                (run-hooks 'minibuffer-exit-hook)
                (agent-ui-test-auc-settle)
                (should-not agent-ui-test-auc-displayed)))
          (remove-hook 'minibuffer-exit-hook #'agent-ui--minibuffer-exit-h)
          (setq agent-ui--after-minibuffer nil))))))

(ert-deftest agent-ui-canvas/a-failing-hook-alone ()
  "A hook's function failing once the change is done: said in *Messages*,
the others called all the same, the request done replying it's done
\(doom-ht6.166): it replied it failed (the agent showing it again), the
canvas not saved, a finished one's countdown not started."
  (agent-ui-test-auc
    (let* ((after nil)
           (changed 0)
           (agent-ui-shown-functions (list (lambda (_id _component) (error "Window is dedicated"))
                                           (lambda (id _component) (push id after))))
           (agent-ui-changed-hook (list (lambda () (cl-incf changed)))))
      (agent-ui-test-clear-messages)
      (let ((reply (agent-ui-do "show" nil '(:id "a" :type "meter" :value 1) canvas)))
        (should (eq (plist-get reply :ok) t)))
      (should (equal after '("a")))
      (should (> changed 0))
      (should (equal (agent-ui-test-auc-text) "1/10\n\n"))
      (should (= (agent-ui-test-messages "failed: Window is dedicated") 1))
      ;; Agent UI's own handlers too.
      (cl-letf (((symbol-function 'agent-ui--pane-shown-h) (lambda (&rest _) (error "Attempt to delete minibuffer"))))
        (setq after nil)
        (should (eq (plist-get (agent-ui-do "show" nil '(:id "b" :type "meter" :value 2) canvas) :ok) t))
        (should (equal after '("b")))))))

(ert-deftest agent-ui-canvas/shown-though-its-pane-cant-open ()
  "Its pane can't open (tiling's \"No room for another pane\"): the component
shown all the same, drawn, its sources started (`agent-ui-shown-functions'),
said; its pane tried again at the next change, opened once there's room
(it was half added: in the canvas's order, not drawn, its source never
started, every later component failing the same way)."
  (agent-ui-test-auc
    (let* ((room nil)
           (shown nil)
           (agent-ui-display-function
            (lambda (b) (if room (push b agent-ui-test-auc-displayed) (user-error "No room for another pane"))))
           (agent-ui-shown-functions (list (lambda (id _component) (push id shown)))))
      (should (equal (agent-ui-show '(:id "a" :type "meter" :value 1)) "a"))
      (should (equal (agent-ui-test-auc-text) "1/10\n\n"))
      (should (equal shown '("a")))
      (should (equal (buffer-local-value 'agent-ui--hidden canvas) "No room for another pane"))
      (should (= (agent-ui-test-messages "can't be shown (No room for another pane)") 1))
      ;; Another: the same, said once.
      (agent-ui-test-clear-messages)
      (agent-ui-show '(:id "b" :type "meter" :value 2))
      (should (equal (agent-ui-test-auc-text) "1/10\n\n2/10\n\n"))
      (should (equal shown '("b" "a")))
      (should (= (agent-ui-test-messages "can't be shown") 0))
      ;; Room made: shown at its next change.
      (setq room t)
      (agent-ui-update "a" '(:value 3))
      (should (equal agent-ui-test-auc-displayed (list canvas)))
      (should-not (buffer-local-value 'agent-ui--hidden canvas))
      (agent-ui-test-auc-flush)
      (should (equal (agent-ui-test-auc-text) "3/10\n\n2/10\n\n"))
      ;; Shown once: its next changes don't show it again.
      (agent-ui-update "a" '(:value 4))
      (should (= (length agent-ui-test-auc-displayed) 1))
      ;; g r tries again too.
      (setq room nil)
      (agent-ui-show '(:id "c" :type "meter"))
      (should (buffer-local-value 'agent-ui--hidden canvas))
      (setq room t)
      (agent-ui-canvas-redraw canvas)
      (should (= (length agent-ui-test-auc-displayed) 2)))))

(ert-deftest agent-ui-canvas/drawn-at-its-windows-width ()
  (agent-ui-test-auc
    ;; In no window: `agent-ui-default-width'.
    (let ((agent-ui-default-width 33))
      (agent-ui-show '(:id "a" :type "meter" :wide t)))
    (should (equal (agent-ui-test-auc-text) "0/10 w33\n\n"))
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer canvas)
      (agent-ui-canvas-redraw)
      ;; A column short of the window's.
      (should (equal (agent-ui-test-auc-text)
                     (format "0/10 w%d\n\n" (1- (window-max-chars-per-line))))))))

(ert-deftest agent-ui-canvas/out-of-its-window-drawn-for-it ()
  "A canvas no window shows (another tab in its pane) still changes, a
run's boxes every second: drawn for the window it was last in, not at the
default width, then drawn again at its window's as it showed it, its
panels widening each time it was shown.  Shown there again: nothing drawn
again.  Never in a window, at the default width: drawn for its window as
it's first shown, not `agent-ui-redraw-delay' later (its narrow drawing
shown first)."
  (agent-ui-test-auc
    (let ((agent-ui-default-width 33)
          (other (get-buffer-create "*test-other*")))
      (unwind-protect
          (save-window-excursion
            (delete-other-windows)
            (agent-ui-show '(:id "a" :type "meter" :wide t))
            (should (equal (agent-ui-test-auc-text) "0/10 w33\n\n"))
            (let ((width (agent-ui-window-columns (selected-window))))
              (should-not (= width 33))
              ;; First shown: drawn for its window at once.
              (set-window-buffer (selected-window) canvas)
              (agent-ui-test-auc-shown (selected-window))
              (should (equal (agent-ui-test-auc-text) (format "0/10 w%d\n\n" width)))
              ;; Another tab shown in its window, then it changes.
              (set-window-buffer (selected-window) other)
              (agent-ui-update "a" '(:value 1))
              (agent-ui-test-auc-flush)
              (should (equal (agent-ui-test-auc-text) (format "1/10 w%d\n\n" width)))
              ;; Its tab shown again: as it was, nothing drawn again.
              (let ((draws agent-ui-test-auc-draws))
                (set-window-buffer (selected-window) canvas)
                (agent-ui-test-auc-shown (selected-window))
                (agent-ui--size-check (selected-window))
                (agent-ui-test-auc-flush)
                (should (= agent-ui-test-auc-draws draws)))))
        (kill-buffer other)))))

;; ====== UPDATES ======

(ert-deftest agent-ui-canvas/to-its-windows-last-column-in-the-gui ()
  "A component drawn for a window takes all its columns in the GUI (a line
that wide fits: a column left empty made its right side twice its left),
one fewer in a terminal (a line as wide as it ends in its cut's $)."
  (cl-letf (((symbol-function 'window-max-chars-per-line) (lambda (&rest _) 99)))
    (should (= (agent-ui-window-columns (selected-window)) 98))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t)))
      (should (= (agent-ui-window-columns (selected-window)) 99)))))

(ert-deftest agent-ui-canvas/updated-later-together ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter" :value 1))
    (setq agent-ui-test-auc-draws 0)
    (should (equal (agent-ui-update "a" '(:value 2)) "a"))
    (agent-ui-update "a" '(:value 3 :max 5))
    ;; Not yet.
    (should (equal (agent-ui-test-auc-text) "1/10\n\n"))
    (should (= agent-ui-test-auc-draws 0))
    ;; Once, with both.
    (agent-ui-test-auc-flush)
    (should (equal (agent-ui-test-auc-text) "3/5\n\n"))
    (should (= agent-ui-test-auc-draws 1))
    ;; nil: back to its default.
    (agent-ui-update "a" '(:max nil))
    (agent-ui-test-auc-flush)
    (should (equal (agent-ui-test-auc-text) "3/10\n\n"))))

(ert-deftest agent-ui-canvas/a-change-leaving-it-as-it-was ()
  "An update or an append leaving a component as it was (a poll's output
the same as last time), a panel's child's too: not redrawn, nor
`agent-ui-changed-hook' run.  Each was a redraw, a save of the whole canvas
and its pane's views measured again, every second a poll ran."
  (let ((panel (agent-ui-type 'panel)))
    (agent-ui-test-auc
      (puthash 'panel panel agent-ui--types)
      (agent-ui-show '(:id "a" :type "meter" :value 1 :marks ("x")))
      (agent-ui-show '(:id "p" :type "panel" :children ((:id "c" :type "meter" :value 2))))
      (agent-ui-test-auc-flush)
      (setq agent-ui-test-auc-draws 0)
      (let* ((changed 0)
             (agent-ui-changed-hook (list (lambda () (cl-incf changed)))))
        (should (equal (agent-ui-update "a" '(:value 1)) "a"))
        (agent-ui-update "a" '(:id "a" :type "meter" :marks ("x")))
        (agent-ui-append "a" '(:marks ()))
        (agent-ui-update "c" '(:value 2))
        (should (= changed 0))
        (should-not (buffer-local-value 'agent-ui--dirty canvas))
        (agent-ui-test-auc-flush)
        (should (= agent-ui-test-auc-draws 0))
        ;; Changed: redrawn, said.
        (agent-ui-append "a" '(:marks ("y")))
        (agent-ui-update "c" '(:value 3))
        (should (= changed 2))
        (agent-ui-test-auc-flush)
        (should (string-prefix-p "1/10 x,y\n\n" (agent-ui-test-auc-text)))
        (should (string-search "3/10" (agent-ui-test-auc-text)))))))

(ert-deftest agent-ui-canvas/glyphs-in-their-cells ()
  "In the GUI, a component's text goes into the canvas evened out
\(`agent-ui-even-glyphs'): the space after a glyph wider than its column
narrower, a panel's border after it in line; in a terminal, as it is."
  (agent-ui-test-auc
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&optional _) t))
              ((symbol-function 'frame-char-width) (lambda (&optional _) 11))
              ((symbol-function 'agent-ui--glyph)
               (lambda (char _face _buffer) (if (eq char ?✎) '(17) '(11)))))
      (agent-ui-show '(:id "a" :type "meter" :marks ("✎ a")))
      (should (equal (agent-ui-test-auc-text) "0/10 ✎ a\n\n"))
      (with-current-buffer canvas
        (should (equal (get-text-property 8 'display) '(space :width (5))))))
    (agent-ui-show '(:id "a" :type "meter" :marks ("✎ b")))
    (agent-ui-test-auc-flush)
    (with-current-buffer canvas
      (should-not (get-text-property 8 'display)))))

(ert-deftest agent-ui-canvas/redrawn-when-the-font-changes ()
  "A frame's font changed (its size): every canvas drawn again, for its new
cells (its window's size in pixels the same, no size change said it); a
size change with the same width in columns but other cells too."
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter"))
    (agent-ui-test-auc-flush)
    (let ((draws agent-ui-test-auc-draws))
      (run-hooks 'after-setting-font-hook)
      (with-current-buffer canvas (should agent-ui--dirty))
      (agent-ui-test-auc-flush)
      (should (= agent-ui-test-auc-draws (1+ draws))))
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer canvas)
      (agent-ui-canvas-redraw)
      (agent-ui-test-auc-flush)
      (let ((draws agent-ui-test-auc-draws))
        ;; Same width, same cells: as it is.
        (agent-ui--size-check (selected-window))
        (agent-ui-test-auc-flush)
        (should (= agent-ui-test-auc-draws draws))
        ;; Same width, other cells: drawn again.
        (with-current-buffer canvas (setq agent-ui--cell '(11 25)))
        (agent-ui--size-check (selected-window))
        (agent-ui-test-auc-flush)
        (should (= agent-ui-test-auc-draws (1+ draws)))
        (with-current-buffer canvas
          (should (equal agent-ui--cell (list (frame-char-width) (frame-char-height)))))))))

(ert-deftest agent-ui-canvas/in-a-terminal-and-the-gui-at-once ()
  "Shown in a graphic frame and a terminal's at once (emacsclient -c and
-t), a canvas is drawn for the terminal's window, its text showing in both
\(drawn for the selected one's, the GUI's, the terminal showed its images'
text, \"chart\", and its glyphs evened out with spaces as wide as pixels
say, a column a pixel there).  Drawn for other cells than before (the
GUI's, now a terminal's): all of it drawn again, not only what changed."
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter"))
    (agent-ui-show '(:id "b" :type "meter"))
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer canvas)
      (let* ((gui (selected-window))
             (tty (split-window-right)))
        (set-window-buffer tty canvas)
        (cl-letf* ((window-frame (symbol-function 'window-frame))
                   ((symbol-function 'window-frame)
                    (lambda (&optional window) (if (eq window tty) 'tty (funcall window-frame window))))
                   ((symbol-function 'display-graphic-p) (lambda (&optional frame) (not (eq frame 'tty)))))
          ;; The selected window the GUI's: the terminal's first.
          (with-current-buffer canvas (should (eq (agent-ui--window) tty))))
        ;; Both alike: the selected one's first, as ever.
        (with-current-buffer canvas (should (eq (agent-ui--window) gui)))))
    (agent-ui-test-auc-flush)
    (with-current-buffer canvas
      (setq agent-ui--cell '(11 25)
            agent-ui-test-auc-draws 0)
      (agent-ui-update "a" '(:value 1))
      (agent-ui--flush)
      (should (= agent-ui-test-auc-draws 2))
      (should (equal agent-ui--cell (list (frame-char-width) (frame-char-height))))
      ;; One drawn at once for other cells: the others soon after.
      (setq agent-ui--cell '(11 25))
      (agent-ui--drawn-at (agent-ui--context))
      (should (equal (sort (copy-sequence agent-ui--dirty) #'string<) '("a" "b"))))))

(ert-deftest agent-ui-canvas/redrawn-when-its-text-is-scaled ()
  "Its text scaled (C-x C-+): drawn again at its window's new width, for its
cells as scaled (no window size changed: drawn for the old ones until g r)."
  (agent-ui-test-auc
    (with-current-buffer canvas (should (memq #'agent-ui--text-scaled text-scale-mode-hook)))
    (save-window-excursion
      (delete-other-windows)
      (switch-to-buffer canvas)
      (agent-ui-show '(:id "a" :type "meter" :wide t))
      (agent-ui-canvas-redraw)
      (let ((columns (window-max-chars-per-line)))
        (should (equal (agent-ui-test-auc-text) (format "0/10 w%d\n\n" (1- columns))))
        ;; As a scaled text's window says.
        (cl-letf (((symbol-function 'window-max-chars-per-line) (lambda (&rest _) 38))
                  ((symbol-function 'window-font-width) (lambda (&rest _) 14)))
          (with-current-buffer canvas (text-scale-increase 3))
          (with-current-buffer canvas (should agent-ui--dirty))
          (agent-ui-test-auc-flush)
          (should (equal (agent-ui-test-auc-text) "0/10 w37\n\n"))
          (with-current-buffer canvas (should (equal (car agent-ui--cell) 14))))
        (with-current-buffer canvas (text-scale-set 0))
        (agent-ui-test-auc-flush)
        (should (equal (agent-ui-test-auc-text) (format "0/10 w%d\n\n" (1- columns))))))))

(ert-deftest agent-ui-canvas/drawn-once-its-window-is-resized ()
  "Its window resized (a border dragged): drawn for its width once that
settles, `agent-ui--resize-delay' after its last change, not at each
width it goes through (all of it was drawn at each, every chart's SVG
made again).  Its updates meanwhile, and one waiting as it started, drawn
then, with the rest; its pane fitted to it then (it measured the old
drawing).  Its height alone changed: nothing waits."
  (agent-ui-test-auc
    (let ((columns 61)
          (agent-ui-redraw-delay 0.01)
          (agent-ui--resize-delay 5)
          (fitted nil))
      (cl-letf (((symbol-function 'window-max-chars-per-line) (lambda (&rest _) columns))
                ((symbol-function 'agent-ui--pane-changed-h) (lambda () (push (current-buffer) fitted))))
        (save-window-excursion
          (delete-other-windows)
          (switch-to-buffer canvas)
          (agent-ui-show '(:id "a" :type "meter" :wide t))
          (agent-ui-show '(:id "b" :type "meter"))
          (agent-ui-canvas-redraw)
          (should (equal (agent-ui-test-auc-text) "0/10 w60\n\n0/10\n\n"))
          (setq agent-ui-test-auc-draws 0)
          (agent-ui-update "a" '(:value 2))
          ;; Dragged through 5 widths, updated on the way: nothing drawn.
          (dotimes (i 5)
            (setq columns (+ 62 i))
            (agent-ui--size-changed (selected-window))
            (when (= i 2)
              (agent-ui-update "b" '(:value 1)))
            (agent-ui-test-timers-run 0.05))
          (should (= agent-ui-test-auc-draws 0))
          (should (equal (agent-ui-test-auc-text) "0/10 w60\n\n0/10\n\n"))
          ;; Let go: drawn once, at its last width, the updates with it,
          ;; then its pane fitted.
          (setq fitted nil)
          (let ((agent-ui--resize-delay 0.01))
            (agent-ui--size-changed (selected-window))
            (should (agent-ui-test-wait-for (lambda () (= agent-ui-test-auc-draws 2)) 2)))
          (agent-ui-test-timers-run 0.05)
          (should (= agent-ui-test-auc-draws 2))
          (should (equal (agent-ui-test-auc-text) "2/10 w65\n\n1/10\n\n"))
          (should (equal fitted (list canvas)))
          (should-not (buffer-local-value 'agent-ui--resize-timer canvas))
          ;; Its height alone: its updates drawn as ever.
          (agent-ui--size-changed (selected-window))
          (should-not (buffer-local-value 'agent-ui--resize-timer canvas))
          (agent-ui-update "b" '(:value 3))
          (should (agent-ui-test-wait-for (lambda () (equal (agent-ui-test-auc-text) "2/10 w65\n\n3/10\n\n")) 2))
          (should (= agent-ui-test-auc-draws 3)))))))

(ert-deftest agent-ui-canvas/redrawn-by-its-timer ()
  (agent-ui-test-auc
    (let ((agent-ui-redraw-delay 0.01))
      (agent-ui-show '(:id "a" :type "meter"))
      (agent-ui-update "a" '(:value 4))
      (with-timeout (2 (ert-fail "Not redrawn"))
        (while (not (equal (agent-ui-test-auc-text) "4/10\n\n"))
          (accept-process-output nil 0.01)))
      (should-not (buffer-local-value 'agent-ui--redraw-timer canvas)))))

(ert-deftest agent-ui-canvas/many-updates-quick ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter"))
    (setq agent-ui-test-auc-draws 0)
    (let ((start (float-time)))
      (dotimes (i 1000)
        (agent-ui-update "a" (list :value i)))
      ;; A thousand updates: well under a second, nothing drawn yet.
      (should (< (- (float-time) start) 1.0)))
    (should (= agent-ui-test-auc-draws 0))
    (agent-ui-test-auc-flush)
    (should (= agent-ui-test-auc-draws 1))
    (should (equal (agent-ui-test-auc-text) "999/10\n\n"))))

(ert-deftest agent-ui-canvas/a-wrong-update-refused ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter" :value 1))
    (agent-ui-show '(:id "b" :type "meter"))
    (should (equal (agent-ui-test-auc-message #'agent-ui-update "c" '(:value 2))
                   (format "no component \"c\" in canvas %s; its components: a, b"
                           agent-ui-default-canvas)))
    (should (string-match-p "must be a number"
                            (agent-ui-test-auc-message #'agent-ui-update "a" '(:value "x"))))
    (should (string-match-p "can't change the type"
                            (agent-ui-test-auc-message #'agent-ui-update "a" '(:type "spinner"))))
    ;; Unchanged.
    (should (equal (agent-ui-get "a") '(:id "a" :type "meter" :value 1)))))

(ert-deftest agent-ui-canvas/appended-to ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter" :marks ("x")))
    (should (equal (agent-ui-append "a" '(:marks ("y" "z"))) "a"))
    (agent-ui-test-auc-flush)
    (should (equal (agent-ui-test-auc-text) "0/10 x,y,z\n\n"))
    (should (string-match-p "only lists"
                            (agent-ui-test-auc-message #'agent-ui-append "a" '(:value 3))))))

(ert-deftest agent-ui-canvas/point-kept ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter"))
    (agent-ui-show '(:id "b" :type "meter" :value 2))
    (with-current-buffer canvas
      ;; On b's text; a grows before it.
      (goto-char (point-min))
      (search-forward "2/")
      (agent-ui-update "a" '(:value 123456 :marks ("long" "marks")))
      (agent-ui--flush)
      (should (looking-at "10\n"))
      (should (looking-back "2/" 2)))))

(ert-deftest agent-ui-canvas/the-mark-kept-in-a-redrawn-component ()
  "The mark inside a component drawn again: kept at its line and column (its
text replaced, it fell to the component's start: a region there, text being
selected, stretched to it), as active as it was (doom-8gh)."
  (agent-ui-test-auc
    (agent-ui-define lines "Its text." :props ((text string "The text")) :text (lambda (p _c) (plist-get p :text)))
    (agent-ui-show '(:id "intro" :type "lines" :text "hello"))
    (agent-ui-show '(:id "t" :type "lines" :text "one\ntwo\nthree"))
    (with-current-buffer canvas
      (agent-ui--flush)
      (let ((transient-mark-mode t))
        (goto-char (point-min))
        (search-forward "two")
        (backward-char 1)
        (push-mark (point) t t)
        (search-forward "thr")
        (agent-ui-update "t" '(:text "ONE\nTWO\nTHREE"))
        (agent-ui--flush)
        (should (equal (buffer-substring-no-properties (region-beginning) (region-end)) "O\nTHR"))
        (should (region-active-p))
        ;; Not active: still where it was.
        (deactivate-mark)
        (agent-ui-update "t" '(:text "one\ntwo\nthree"))
        (agent-ui--flush)
        (should-not (region-active-p))
        (should (equal (buffer-substring-no-properties (mark) (point)) "o\nthr"))))))


(ert-deftest agent-ui-canvas/point-kept-in-a-redrawn-component ()
  "Point, a window's point and its start inside a component drawn again:
kept at their line and column in it (its text replaced, they went to its
start); past its new end, at its end."
  (agent-ui-test-auc
    (agent-ui-define lines "Its text." :props ((text string "The text")) :text (lambda (p _c) (plist-get p :text)))
    (agent-ui-show '(:id "intro" :type "lines" :text "hello"))
    (agent-ui-show '(:id "t" :type "lines" :text "one\ntwo\nthree\nfour"))
    (with-current-buffer canvas
      (agent-ui--flush)
      (goto-char (point-min))
      (search-forward "three")
      (backward-char 2)
      (agent-ui-update "t" '(:text "ONE\nTWO\nTHREE\nFOUR"))
      (agent-ui--flush)
      (should (looking-at "EE"))
      ;; Shorter: on its last line.
      (agent-ui-update "t" '(:text "just one"))
      (agent-ui--flush)
      (should (equal (buffer-substring-no-properties (line-beginning-position) (line-end-position)) "just one"))
      ;; Before it: where it was.
      (goto-char (+ (point-min) 2))
      (agent-ui-update "t" '(:text "again\nand again"))
      (agent-ui--flush)
      (should (= (point) (+ (point-min) 2))))
    ;; A window showing it, not selected: its point and start kept.
    (save-window-excursion
      (delete-other-windows)
      (let ((window (split-window)))
        (set-window-buffer window canvas)
        (agent-ui-update "t" '(:text "a\nb\nc\nd\ne"))
        (with-current-buffer canvas (agent-ui--flush))
        (let ((d (with-current-buffer canvas
                   (goto-char (point-min)) (search-forward "d") (match-beginning 0))))
          (set-window-point window d)
          (set-window-start window d)
          (with-current-buffer canvas (goto-char (point-min)))
          (agent-ui-update "t" '(:text "A\nB\nC\nD\nE"))
          (with-current-buffer canvas (agent-ui--flush))
          (with-current-buffer canvas
            (should (equal (char-after (window-point window)) ?D))
            (should (equal (char-after (window-start window)) ?D))))))))

;; ====== REMOVING ======

(ert-deftest agent-ui-canvas/removed ()
  (agent-ui-test-auc
    (dolist (id '("a" "b" "c"))
      (agent-ui-show (list :id id :type "meter" :title id)))
    (should (equal (agent-ui-remove "b") "b"))
    (should (equal (agent-ui-test-auc-text) "a\n0/10\n\nc\n0/10\n\n"))
    ;; A pending redraw of it: forgotten.
    (agent-ui-update "c" '(:value 5))
    (agent-ui-remove "c")
    (agent-ui-test-auc-flush)
    (should (equal (agent-ui-test-auc-text) "a\n0/10\n\n"))
    (should (string-match-p "no component \"c\"" (agent-ui-test-auc-message #'agent-ui-remove "c")))
    ;; Shown again: at the end.
    (agent-ui-show '(:id "b" :type "meter"))
    (should (equal (agent-ui-test-auc-text) "a\n0/10\n\n0/10\n\n"))
    (agent-ui-clear)
    (should (equal (agent-ui-test-auc-text) ""))
    (should-not (agent-ui-components))))

(ert-deftest agent-ui-canvas/empty-its-pane-closes ()
  "Cleared, or its last component removed: its pane closes (it stayed open,
empty); shown again, it opens. A pane made for it (a new window: tiling's,
with nothing before; display-buffer's, marked so) closes; a window that
showed another buffer goes back to it; a frame's last window stays."
  (agent-ui-test-auc
    (save-window-excursion
      (delete-other-windows)
      (let* ((window nil)
             (agent-ui-display-function
              (lambda (b)
                (setq window (split-window (frame-root-window) nil 'right))
                (set-window-buffer window b)
                ;; As tiling makes it: nothing shown there before.
                (set-window-prev-buffers window nil))))
        (agent-ui-show '(:id "a" :type "meter"))
        (agent-ui-show '(:id "b" :type "meter"))
        (should (eq (window-buffer window) canvas))
        (agent-ui-remove "a")
        (should (eq (window-buffer window) canvas))
        (agent-ui-remove "b")
        (should-not (window-live-p window))
        (should (one-window-p))
        ;; Shown again: a pane; cleared: gone.
        (agent-ui-show '(:id "c" :type "meter"))
        (should (window-live-p window))
        (agent-ui-clear)
        (should-not (window-live-p window))
        (should (buffer-live-p canvas)))
      ;; Made by display-buffer for it (marked so): closes, though the split
      ;; window showed another buffer first.
      (let* ((window nil)
             (agent-ui-display-function
              (lambda (b)
                (setq window (split-window (frame-root-window) nil 'right))
                (set-window-buffer window b)
                (set-window-parameter window 'quit-restore (list 'window 'window (selected-window) b)))))
        (agent-ui-show '(:id "d" :type "meter"))
        (agent-ui-clear)
        (should-not (window-live-p window)))
      ;; A window that showed another buffer: back to it.
      (let ((other (get-buffer-create "*test-before*")))
        (unwind-protect
            (let* ((window (split-window (frame-root-window) nil 'right))
                   (agent-ui-display-function (lambda (b) (set-window-buffer window b))))
              (set-window-buffer window other)
              (agent-ui-show '(:id "e" :type "meter"))
              (should (eq (window-buffer window) canvas))
              (agent-ui-clear)
              (should (window-live-p window))
              (should (eq (window-buffer window) other)))
          (kill-buffer other)))
      ;; The frame's last window: stays.
      (delete-other-windows)
      (let ((agent-ui-display-function (lambda (b) (set-window-buffer (selected-window) b)
                                         (set-window-prev-buffers (selected-window) nil))))
        (agent-ui-show '(:id "f" :type "meter"))
        (agent-ui-clear)
        (should (window-live-p (selected-window)))))))

(defun agent-ui-test-auc-shown (window)
  "WINDOW's buffer's `window-buffer-change-functions' run, as redisplay
does (batch Emacs's doesn't)."
  (with-current-buffer (window-buffer window)
    (run-hook-with-args 'window-buffer-change-functions window)))

(ert-deftest agent-ui-canvas/emptied-out-of-sight-closes-once-shown ()
  "Emptied while its window wasn't live (another workspace's, a window
configuration saved): that window, restored, closes once it shows it (it
stayed, empty), as its pane would have: back to the buffer before it, or
deleted when made for it. Shown again with a component, or a canvas never
emptied (fresh), it stays."
  (agent-ui-test-auc
    (let ((other (get-buffer-create "*test-before*")))
      (unwind-protect
          (save-window-excursion
            (delete-other-windows)
            (set-window-buffer (selected-window) other)
            ;; A fresh canvas shown empty: stays.
            (set-window-buffer (selected-window) canvas)
            (agent-ui-test-auc-shown (selected-window))
            (should (eq (window-buffer (selected-window)) canvas))
            ;; A tab beside the buffer before it (as the workspace had it).
            (agent-ui-show '(:id "a" :type "meter"))
            (let ((state (window-state-get (frame-root-window) t)))
              ;; Out of sight (the workspace left): no live window shows it.
              (set-window-buffer (selected-window) other)
              (should-not (get-buffer-window canvas t))
              (agent-ui-remove "a")
              (should (buffer-live-p canvas))
              ;; Back (the workspace's layout restored): the canvas, empty.
              (window-state-put state (frame-root-window))
              (should (eq (window-buffer (selected-window)) canvas))
              (agent-ui-test-auc-shown (selected-window))
              (should (eq (window-buffer (selected-window)) other))
              ;; Its own pane, made for it: deleted.
              (let ((pane (split-window (selected-window) nil 'right)))
                (set-window-buffer pane canvas)
                (set-window-prev-buffers pane nil)
                (agent-ui-test-auc-shown pane)
                (should-not (window-live-p pane)))
              ;; Shown again with a component: it stays, as before.
              (agent-ui-show '(:id "b" :type "meter"))
              (set-window-buffer (selected-window) canvas)
              (agent-ui-test-auc-shown (selected-window))
              (should (eq (window-buffer (selected-window)) canvas))
              ;; The hook run for a window it just left (redisplay runs it
              ;; for the buffer before too): that window left alone.
              (agent-ui-remove "b")
              (set-window-buffer (selected-window) other)
              (with-current-buffer canvas
                (run-hook-with-args 'window-buffer-change-functions (selected-window)))
              (should (eq (window-buffer (selected-window)) other))))
        (kill-buffer other)))))

;; ====== ANIMATION ======

(ert-deftest agent-ui-canvas/animated-while-there-are ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "a" :type "meter"))
    (should-not (buffer-local-value 'agent-ui--animation-due canvas))
    (should-not agent-ui--clock)
    (agent-ui-show '(:id "s" :type "spinner"))
    (should (eql (buffer-local-value 'agent-ui--animation-due canvas) 0))
    (should (memq agent-ui--clock timer-list))
    ;; A frame: drawn only while the canvas is in a window.
    (agent-ui--frame canvas)
    (should (equal (agent-ui-test-auc-text) "0/10\n\nspin 0\n\n"))
    (save-window-excursion
      (switch-to-buffer canvas)
      (agent-ui--frame canvas)
      (agent-ui--frame canvas))
    (should (equal (agent-ui-test-auc-text) "0/10\n\nspin 2\n\n"))
    ;; None left: not animated, the clock stopped.
    (agent-ui-remove "s")
    (should-not (buffer-local-value 'agent-ui--animation-due canvas))
    (should-not agent-ui--clock)))

(ert-deftest agent-ui-canvas/animation-stopped-while-hidden ()
  "A frame checks only the components animated, not every one; in no window,
the canvas's animation stops, and starts again once it's shown
\(doom-ht6.113)."
  (agent-ui-test-auc
    (agent-ui-define blinker "Animated while ON." :props ((on boolean "Animated"))
      :animated (lambda (props) (eq (plist-get props :on) t))
      :text (lambda (_props _ctx) "blink"))
    (dotimes (i 3)
      (agent-ui-show (list :id (format "m%d" i) :type "meter")))
    (agent-ui-show '(:id "b" :type "blinker"))
    (agent-ui-show '(:id "s" :type "spinner"))
    (should (buffer-local-value 'agent-ui--animation-due canvas))
    (save-window-excursion
      (switch-to-buffer canvas)
      (let ((checked nil))
        (cl-letf* ((check (symbol-function 'agent-ui-check))
                   ((symbol-function 'agent-ui-check)
                    (lambda (type component)
                      (push (plist-get component :type) checked)
                      (funcall check type component))))
          (agent-ui--frame canvas)
          (agent-ui--frame canvas))
        (should-not (member "blinker" checked))
        (should (equal (agent-ui-test-auc-text) "0/10\n\n0/10\n\n0/10\n\nblink\n\nspin 2\n\n"))))
    ;; In no window: its animation stopped, nothing drawn.
    (agent-ui--frame canvas)
    (should-not (buffer-local-value 'agent-ui--animation-due canvas))
    (should (string-suffix-p "spin 2\n\n" (agent-ui-test-auc-text)))
    ;; Shown again: started again.
    (save-window-excursion
      (switch-to-buffer canvas)
      (with-current-buffer canvas
        (run-hook-with-args 'window-buffer-change-functions (selected-window)))
      (should (buffer-local-value 'agent-ui--animation-due canvas))
      (agent-ui--frame canvas)
      (should (string-suffix-p "spin 3\n\n" (agent-ui-test-auc-text))))))

;; doom-ijuj.19
(ert-deftest agent-ui-canvas/no-frame-on-a-frame-not-seen ()
  "A canvas whose windows are on frames iconified or invisible alone isn't
drawn by its animation's frames: Emacs doesn't show them, and its
spinner was drawn 7 times a second all the same.  Animated still, it's
looked at again a second later (no hook says they're shown again), the
clock waiting for it; seen again, its next frame draws it."
  (agent-ui-test-auc
    (agent-ui-show '(:id "s" :type "spinner"))
    (save-window-excursion
      (switch-to-buffer canvas)
      (agent-ui--frame canvas)
      (should (equal (agent-ui-test-auc-text) "spin 1\n\n"))
      (let ((visible t))
        (cl-letf* ((frame-visible (symbol-function 'frame-visible-p))
                   ((symbol-function 'frame-visible-p)
                    (lambda (frame)
                      (if (eq frame (selected-frame)) visible (funcall frame-visible frame)))))
          (dolist (state '(icon nil))
            (setq visible state)
            (agent-ui--frame canvas)
            (should (equal (agent-ui-test-auc-text) "spin 1\n\n"))
            (should (memq canvas agent-ui--animating))
            (with-current-buffer canvas
              (should (> agent-ui--animation-due (+ (float-time) 0.9))))
            (should (> (- (timer-until agent-ui--clock nil)) 0.9)))
          (setq visible t)
          (agent-ui--frame canvas)
          (should (equal (agent-ui-test-auc-text) "spin 2\n\n")))))))

;; doom-ijuj.19
(ert-deftest agent-ui-canvas/no-frame-for-what-is-folded-away ()
  "A component of a folded section isn't drawn by its canvas's animation:
hidden, it was drawn each frame all the same.  The canvas animated
still, the frame after it's unfolded draws it."
  (agent-ui-test-auc
    (agent-ui-section canvas "f" :title "F")
    (agent-ui-show '(:id "m" :type "meter"))
    (agent-ui-show '(:id "s" :type "spinner") :section "f")
    (save-window-excursion
      (switch-to-buffer canvas)
      (agent-ui-test-auc-flush)
      (agent-ui--frame canvas)
      (should (string-suffix-p "spin 1\n\n" (agent-ui-test-auc-text)))
      (agent-ui-section canvas "f" :folded t)
      (agent-ui-test-auc-flush)
      (agent-ui--frame canvas)
      (agent-ui--frame canvas)
      (should (string-suffix-p "spin 1\n\n" (agent-ui-test-auc-text)))
      (with-current-buffer canvas
        (should (equal agent-ui--animated '("f/s")))
        (should (eql agent-ui--animation-due 0)))
      (agent-ui-section canvas "f" :folded nil)
      (agent-ui-test-auc-flush)
      (agent-ui--frame canvas)
      (should (string-suffix-p "spin 2\n\n" (agent-ui-test-auc-text))))))

;; doom-ijuj.19
(ert-deftest agent-ui-canvas/no-frame-for-what-is-scrolled-away ()
  "A component out of its window's start and end isn't drawn by its
canvas's animation, nor a running section's divider: scrolled away, they
were drawn each frame all the same.  The canvas animated still, each
frame looks again: one back in view is drawn."
  (agent-ui-test-auc
    (agent-ui-show '(:id "s" :type "spinner"))
    (dotimes (i 3)
      (agent-ui-show (list :id (format "m%d" i) :type "meter")))
    (agent-ui-show '(:id "t" :type "spinner"))
    (agent-ui-section canvas "r" :title "R" :state 'running)
    (save-window-excursion
      (switch-to-buffer canvas)
      (agent-ui-test-auc-flush)
      (let ((end nil)
            (dividers 0))
        (cl-letf* ((window-end (symbol-function 'window-end))
                   ((symbol-function 'window-end)
                    (lambda (&optional window update) (or end (funcall window-end window update))))
                   (draw-section (symbol-function 'agent-ui--draw-section))
                   ((symbol-function 'agent-ui--draw-section)
                    (lambda (section ctx) (cl-incf dividers) (funcall draw-section section ctx))))
          (cl-flet ((start (id)
                      (with-current-buffer canvas
                        (marker-position (agent-ui--entry-start (gethash id agent-ui--entries)))))
                    (spins (first last)
                      (string-prefix-p (format "spin %d\n\n0/10\n\n0/10\n\n0/10\n\nspin %d\n\n" first last)
                                       (agent-ui-test-auc-text))))
            (agent-ui--frame canvas)
            (should (spins 1 1))
            (should (= dividers 1))
            ;; Its window ending before the last spinner: the first alone drawn.
            (setq end (start "t"))
            (agent-ui--frame canvas)
            (should (spins 2 1))
            (should (= dividers 1))
            (with-current-buffer canvas
              (should (equal agent-ui--animated '("s" "t")))
              (should (eql agent-ui--animation-due 0)))
            ;; Scrolled past the first: the last drawn, the divider too.
            (setq end nil)
            (set-window-start (selected-window) (start "m0"))
            (agent-ui--frame canvas)
            (should (spins 2 3))
            (should (= dividers 2))))))))

;; doom-ht6.161
(ert-deftest agent-ui-canvas/a-frame-checks-what-changed ()
  "An animation's frames check a component once, until it changes: a frame
checked it twice (whether it's animated, as it's drawn), a panel's
children each time; a still child's lines are padded and framed once.
Drawn as without the frames' memo."
  (let ((panel (agent-ui-type 'panel)))
   (agent-ui-test-auc
    (puthash 'panel panel agent-ui--types)
    (agent-ui-show '(:id "p" :type "panel" :title "Run"
                     :children ((:id "s" :type "spinner") (:id "m" :type "meter" :value 3))))
    (save-window-excursion
      (switch-to-buffer canvas)
      (let ((agent-ui-animation-share 1000)
            (checked 0))
        (agent-ui--frame canvas)
        (cl-letf* ((check (symbol-function 'agent-ui--check))
                   ((symbol-function 'agent-ui--check)
                    (lambda (type component) (cl-incf checked) (funcall check type component))))
          (let ((draws agent-ui-test-auc-draws))
            (agent-ui--frame canvas)
            (agent-ui--frame canvas)
            ;; The spinner's own drawing aside, nothing checked again, the
            ;; meter not drawn again.
            (should (= checked 0))
            (should (= agent-ui-test-auc-draws draws)))
          (should (string-search "spin 3" (agent-ui-test-auc-text)))
          ;; Its text as a fresh drawing has it.
          (let ((framed (agent-ui-test-auc-text)))
            (with-current-buffer canvas
              (agent-ui--draw (gethash "p" agent-ui--entries) (agent-ui--context)))
            (should (equal (agent-ui-test-auc-text) framed)))
          ;; Changed: checked again (as it's drawn again, its frames then
          ;; reusing that).
          (setq checked 0)
          (agent-ui-update "p" '(:title "Run 2"))
          (agent-ui-test-auc-flush)
          (agent-ui--frame canvas)
          (should (> checked 0))))))))

(ert-deftest agent-ui-canvas/a-slow-animation-drawn-less-often ()
  "A component whose frame takes long is drawn less often: its next frame
waits until its last one's time is `agent-ui-animation-share' of the time
since, a second at most; changed, it's drawn at once."
  (agent-ui-test-auc
    (let ((now 100.0) (agent-ui-animation-share 0.1) (drawn 0))
      (agent-ui-define slow "Takes 50 ms a frame." :animated t
        :text (lambda (_props ctx) (cl-incf drawn) (cl-incf now 0.05) (format "slow %d" (plist-get ctx :tick))))
      (agent-ui-show '(:id "s" :type "slow"))
      (save-window-excursion
        (switch-to-buffer canvas)
        (cl-letf (((symbol-function 'float-time) (lambda (&optional _) now)))
          (setq drawn 0)
          (agent-ui--frame canvas)
          (should (= drawn 1))
          ;; 50 ms: the next no sooner than 0.5 s after it began.
          (cl-incf now 0.15)
          (agent-ui--frame canvas)
          (should (= drawn 1))
          (cl-incf now 0.35)
          (agent-ui--frame canvas)
          (should (= drawn 2))
          ;; Changed: drawn at the next frame.
          (agent-ui-update "s" '(:title "x"))
          (agent-ui-test-auc-flush)
          (setq drawn 0)
          (cl-incf now 0.01)
          (agent-ui--frame canvas)
          (should (= drawn 1)))))))

(ert-deftest agent-ui-canvas/a-frame-replaces-the-lines-that-changed ()
  "A frame puts in only the lines that changed (a spinner's), the others
left as they are in the buffer, not copied and inserted again: a big
panel beside a spinner was garbage collected for 120 ms every second.
One whose lines grow or shrink is drawn whole; either way, as a fresh
drawing has it."
  (agent-ui-test-auc
    (agent-ui-define ticker "A still line, then one that ticks, then a still one." :animated t
      :text (lambda (_props ctx)
              (format "still above\ntick %d\n%sstill below" (plist-get ctx :tick)
                      (if (cl-evenp (plist-get ctx :tick)) "" "grown\n"))))
    (agent-ui-show '(:id "t" :type "ticker"))
    (save-window-excursion
      (switch-to-buffer canvas)
      (let ((agent-ui-animation-share 1000))
        (with-current-buffer canvas (setq agent-ui--tick 1))
        ;; Tick 2: drawn whole (no frame before it), kept.
        (agent-ui--frame canvas)
        (should (equal (agent-ui-test-auc-text) "still above\ntick 2\nstill below\n\n"))
        ;; Its still lines marked in the buffer: kept by a frame that changes
        ;; another line alone... but tick 3 grows: drawn whole, the mark gone.
        (cl-flet ((mark () (with-current-buffer canvas
                             (save-excursion
                               (goto-char (point-min))
                               (search-forward "still above")
                               (let ((inhibit-read-only t))
                                 (put-text-property (match-beginning 0) (match-end 0) 'probe t)))))
                  (marked () (with-current-buffer canvas
                               (save-excursion
                                 (goto-char (point-min))
                                 (search-forward "still above")
                                 (get-text-property (match-beginning 0) 'probe)))))
          (mark)
          (agent-ui--frame canvas)
          (should (equal (agent-ui-test-auc-text) "still above\ntick 3\ngrown\nstill below\n\n"))
          (should-not (marked))
          ;; Tick 4 shrinks back (whole), tick 5 grows again (whole); then a
          ;; frame of as many lines: its still line left as it was.
          (agent-ui--frame canvas)
          (agent-ui--frame canvas)
          (mark)
          (with-current-buffer canvas (cl-incf agent-ui--tick))
          (agent-ui--frame canvas)
          (should (equal (agent-ui-test-auc-text) "still above\ntick 7\ngrown\nstill below\n\n"))
          (should (marked))
          ;; As a fresh drawing has it, its id on every line.
          (let ((framed (agent-ui-test-auc-text)))
            (with-current-buffer canvas
              (should (equal (get-text-property (+ 2 (point-min)) 'agent-ui-id) "t"))
              (save-excursion
                (goto-char (point-min))
                (search-forward "tick 7")
                (should (equal (get-text-property (match-beginning 0) 'agent-ui-id) "t")))
              (agent-ui--draw (gethash "t" agent-ui--entries) (agent-ui--context)))
            (should (equal (agent-ui-test-auc-text) framed))))))))

(ert-deftest agent-ui-canvas/a-garbage-collection-isnt-a-frames-time ()
  "A garbage collection that comes in a frame isn't counted as its time:
Emacs's (120 ms in a big one, every few seconds) held its animation a
second after each."
  (agent-ui-test-auc
    (let ((now 100.0) (agent-ui-animation-share 0.1) (drawn 0))
      (agent-ui-define collected "A garbage collection in each frame." :animated t
        :text (lambda (_props ctx)
                (cl-incf drawn) (cl-incf now 0.13) (cl-incf gc-elapsed 0.125)
                (format "frame %d" (plist-get ctx :tick))))
      (agent-ui-show '(:id "c" :type "collected"))
      (save-window-excursion
        (switch-to-buffer canvas)
        (let ((gc-elapsed gc-elapsed))
          (cl-letf (((symbol-function 'float-time) (lambda (&optional _) now)))
            (setq drawn 0)
            (agent-ui--frame canvas)
            ;; 5 ms its own: the next frame drawn.
            (cl-incf now 0.15)
            (agent-ui--frame canvas)
            (should (= drawn 2))))))))

;; doom-ht6.172
(ert-deftest agent-ui-canvas/a-frames-redisplay-is-its-time-too ()
  "A frame's time counts Emacs's redisplay of it, not only its drawing:
a spinner beside a chart's slices took 1 ms to draw, 15 to show, and was
never drawn less often.  Its redisplay done in the frame, and timed; none
when nothing was drawn."
  (agent-ui-test-auc
    (let ((now 100.0) (agent-ui-animation-share 0.1) (drawn 0) (shown 0))
      (agent-ui-define quick "Drawn at once, shown in 50 ms." :animated t
        :text (lambda (_props ctx) (cl-incf drawn) (format "quick %d" (plist-get ctx :tick))))
      (agent-ui-show '(:id "q" :type "quick"))
      (save-window-excursion
        (switch-to-buffer canvas)
        (cl-letf (((symbol-function 'float-time) (lambda (&optional _) now))
                  ((symbol-function 'redisplay) (lambda (&optional _) (cl-incf shown) (cl-incf now 0.05) t)))
          (setq drawn 0)
          (agent-ui--frame canvas)
          (should (= drawn 1))
          (should (= shown 1))
          ;; 50 ms to show: the next no sooner than 0.5 s after it began.
          (cl-incf now 0.15)
          (agent-ui--frame canvas)
          (should (= drawn 1))
          (should (= shown 1))
          (cl-incf now 0.35)
          (agent-ui--frame canvas)
          (should (= drawn 2))
          (should (= shown 2)))))))

;; doom-ijuj.14
(ert-deftest agent-ui-canvas/a-frame-that-changes-nothing-isnt-shown ()
  "A frame whose drawing left the canvas as it was forces no redisplay: a
countdown drawn the same 0.15 s apart had Emacs redisplay 7 times a
second, for nothing.  One that changed it is redisplayed."
  (agent-ui-test-auc
    (let ((shown 0)
          (still "still"))
      (agent-ui-define same "Animated, drawn the same." :animated t
        :text (lambda (_props _ctx) still))
      (agent-ui-show '(:id "s" :type "same"))
      (save-window-excursion
        (switch-to-buffer canvas)
        (cl-letf (((symbol-function 'redisplay) (lambda (&optional _) (cl-incf shown) t)))
          (agent-ui--frame canvas)
          (agent-ui--frame canvas)
          (should (= shown 0))
          (should (equal (agent-ui-test-auc-text) "still\n\n"))
          ;; Its drawing changed: shown.
          (setq still "moved")
          (agent-ui--frame canvas)
          (should (= shown 1))
          (should (equal (agent-ui-test-auc-text) "moved\n\n")))))))

(ert-deftest agent-ui-canvas/a-frame-waits-for-what-changes ()
  "A component whose type says when its drawing changes next (its :animated
a number of seconds) isn't drawn again before then, and its canvas's
frame and the clock wait till then: a countdown an hour past its end was
drawn 400 times a minute, the same.  A change brings a frame back at once."
  (agent-ui-test-auc
    (let* ((now 100.0)
           (agent-ui-clock (lambda () now))
           (drawn 0))
      ;; Its text changes every 5 s.
      (agent-ui-define fives "Its text changes every five seconds."
        :animated (lambda (_props) (- (* 5 (1+ (floor now 5))) now))
        :text (lambda (_props _ctx) (cl-incf drawn) (format "fives %d" (floor now 5))))
      (agent-ui-show '(:id "f" :type "fives"))
      (save-window-excursion
        (switch-to-buffer canvas)
        (setq drawn 0)
        (agent-ui--frame canvas)
        (should (= drawn 1))
        ;; Its frame and the clock wait for the next change, 5 s away, not
        ;; 0.15.
        (with-current-buffer canvas
          (should (> agent-ui--animation-due (+ (float-time) 4.5)))
          (should (> (- (timer-until agent-ui--clock nil)) 4.5)))
        (dotimes (_ 30)
          (setq now (+ now 0.15))
          (agent-ui--frame canvas))
        (should (= drawn 1))
        (setq now 105.05)
        (agent-ui--frame canvas)
        (should (= drawn 2))
        (should (equal (agent-ui-test-auc-text) "fives 21\n\n"))
        ;; Another component shown: a frame soon again, a spinner's too.
        (agent-ui-show '(:id "s" :type "spinner"))
        (agent-ui-test-auc-flush)
        (with-current-buffer canvas
          (should (eql agent-ui--animation-due 0))
          (should (<= (- (timer-until agent-ui--clock nil)) agent-ui-animation-interval)))
        (let ((before (agent-ui-test-auc-text)))
          (agent-ui--frame canvas)
          (should-not (equal (agent-ui-test-auc-text) before))
          (should (string-prefix-p "fives 21\n" (agent-ui-test-auc-text))))
        ;; A spinner each frame: at each tick.
        (with-current-buffer canvas
          (should (eql agent-ui--animation-due 0)))))))

;; doom-ijuj.15
(ert-deftest agent-ui-canvas/one-clock-for-every-canvas ()
  "Every animated canvas's frame is drawn at the tick of one timer, then
shown in one redisplay: each canvas had a timer of its own, each at its
own time, each forcing a redisplay (three canvases animated, three a
tick).  A canvas waiting for a later frame isn't drawn at the ticks
before it; the clock waits for it when none is due sooner, and stops
with the last canvas animated."
  (agent-ui-test-auc
    (let* ((before (copy-sequence timer-list))
           (name (make-temp-name "test-other-"))
           (other (agent-ui-canvas name))
           (shown 0))
      (unwind-protect
          (cl-labels ((animation-timers ()
                        (seq-filter (lambda (timer) (and (not (memq timer before))
                                                         (eql (timer--repeat-delay timer) agent-ui-animation-interval)))
                                    timer-list))
                      (tick ()
                        ;; Each animation timer run, as Emacs runs them.
                        (dolist (timer (animation-timers))
                          (apply (timer--function timer) (timer--args timer)))))
            (agent-ui-show '(:id "s" :type "spinner"))
            (agent-ui-show '(:id "t" :type "spinner") :canvas name)
            (should (= (length (animation-timers)) 1))
            (save-window-excursion
              (delete-other-windows)
              (switch-to-buffer canvas)
              (set-window-buffer (split-window) other)
              (cl-letf (((symbol-function 'redisplay) (lambda (&optional _) (cl-incf shown) t)))
                (tick)
                (should (equal (agent-ui-test-auc-text) "spin 1\n\n"))
                (should (equal (agent-ui-test-auc-text other) "spin 1\n\n"))
                (should (= shown 1))
                ;; The other canvas's frame a minute away: not drawn till then.
                (with-current-buffer other
                  (agent-ui--animate-at (+ (float-time) 60)))
                (tick)
                (should (equal (agent-ui-test-auc-text) "spin 2\n\n"))
                (should (equal (agent-ui-test-auc-text other) "spin 1\n\n"))
                (should (<= (- (timer-until agent-ui--clock nil)) agent-ui-animation-interval))
                ;; None due sooner: the clock waits for it.
                (agent-ui-remove "s")
                (should (> (- (timer-until agent-ui--clock nil)) 50))
                (should (= (length (animation-timers)) 1))
                ;; The last one gone: the clock stopped.
                (kill-buffer other)
                (should-not agent-ui--clock)
                (should-not (animation-timers)))))
        (when (buffer-live-p other)
          (kill-buffer other))))))

(ert-deftest agent-ui-canvas/no-frame-inside-a-frame ()
  "A frame's redisplay runs the timers due, as Emacs's `redisplay' does:
the animation clock's tick, behind (a slow first drawing, Emacs busy),
drew another frame inside the first, and that one's redisplay another
(CI's Emacs 29.1: a panel's spinner drawn 9 times in 5 frames).  The
clock's next tick draws it instead: a frame each."
  (agent-ui-test-auc
    (agent-ui-show '(:id "s" :type "spinner"))
    (save-window-excursion
      (switch-to-buffer canvas)
      (let ((ticks 0))
        (cl-letf (((symbol-function 'redisplay)
                   (lambda (&optional _)
                     (when (< (cl-incf ticks) 3)
                       (agent-ui--clock-tick))
                     t)))
          (agent-ui--frame canvas)
          (agent-ui--frame canvas))
        (should (= ticks 2)))
      (should (equal (agent-ui-test-auc-text) "spin 2\n\n"))
      (with-current-buffer canvas
        (should (eql agent-ui--animation-due 0))))))

(ert-deftest agent-ui-canvas/a-frame-at-a-new-width-draws-its-component-once ()
  "A frame drawing an animated component at its window's width, the canvas
drawn at another (out of a window, at the default width): the others
drawn again soon at it, not that one, drawn at it now.  The redraw asked
for the others drew it again (CI's Emacs 29.1: a panel's progress bar 6
times in 5 frames, the first slow enough for that redraw's timer to run
in its redisplay)."
  (agent-ui-test-auc
    (let ((spins 0))
      (agent-ui-define spinner "Spins, counted." :animated t
        :text (lambda (_props ctx) (cl-incf spins) (format "spin %d" (plist-get ctx :tick))))
      (agent-ui-show '(:id "s" :type "spinner"))
      (agent-ui-show '(:id "m" :type "meter" :value 3 :wide t))
      (agent-ui-test-auc-flush)
      (save-window-excursion
        (switch-to-buffer canvas)
        (let ((width (plist-get (agent-ui--context) :width)))
          (should-not (equal width agent-ui--width))
          (setq spins 0
                agent-ui-test-auc-draws 0)
          (agent-ui--frame canvas)
          ;; The redraw's timer, due.
          (agent-ui-test-auc-flush)
          (should (= spins 1))
          (should (= agent-ui-test-auc-draws 1))
          (should (equal (agent-ui-test-auc-text) (format "spin 1\n\n3/10 w%d\n\n" width))))))))

(ert-deftest agent-ui-canvas/a-canvas-whose-frame-fails-alone ()
  "A canvas whose frame fails is left out of the clock's tick, the others
drawn and shown: each had a timer of its own, one failing stopped no
other."
  (agent-ui-test-auc
    (let* ((name (make-temp-name "test-other-"))
           (other (agent-ui-canvas name))
           (inhibit-message t))
      (unwind-protect
          (progn
            (agent-ui-show '(:id "s" :type "spinner"))
            (agent-ui-show '(:id "t" :type "spinner") :canvas name)
            (save-window-excursion
              (delete-other-windows)
              (switch-to-buffer canvas)
              (set-window-buffer (split-window) other)
              (cl-letf* ((draw (symbol-function 'agent-ui--draw))
                         ((symbol-function 'agent-ui--draw)
                          (lambda (entry ctx)
                            (when (eq (current-buffer) canvas)
                              (error "Boom"))
                            (funcall draw entry ctx)))
                         ;; As Emacs runs: Emacs 29's ERT turns it on, and a
                         ;; demoted error then enters its debugger, failing
                         ;; the test (`condition-case-unless-debug').
                         (debug-on-error nil))
                (agent-ui--frame canvas other))
              (should (equal (agent-ui-test-auc-text) "spin 0\n\n"))
              (should (equal (agent-ui-test-auc-text other) "spin 1\n\n"))
              ;; Still animated: its next frame at the next tick.
              (should (eql (buffer-local-value 'agent-ui--animation-due canvas) 0))))
        (kill-buffer other)))))

;; doom-ht6.171, doom-ijuj.13
(defmacro agent-ui-test-auc-images (&rest body)
  "BODY with the images canvases replaced as none yet, the time `now' (from
100), the image cache `cache' bytes big, and `flushed' the images flushed
\(their :data, each with its frame), the last first.  Also a `picture' type,
an SVG W wide."
  (declare (indent 0))
  `(let ((agent-ui--images-replaced (make-hash-table :test #'equal))
         (agent-ui--images-timer nil)
         (agent-ui--images-flushed nil)
         (now 100.0)
         (cache 0)
         (flushed nil))
     (agent-ui-define picture "An SVG W wide." :props ((w number "Width" :default 10))
       :text (lambda (props _ctx)
               (propertize "pic" 'display (list 'image :type 'svg :scale 1
                                                :data (agent-ui-test-auc-picture-data (plist-get props :w))))))
     (cl-letf* ((agent-ui-clock (lambda () now))
                ((symbol-function 'image-cache-size) (lambda () cache))
                ((symbol-function 'image-flush)
                 (lambda (spec &optional frame) (push (cons (plist-get (cdr spec) :data) frame) flushed))))
       (unwind-protect (progn ,@body)
         (when (timerp agent-ui--images-timer)
           (cancel-timer agent-ui--images-timer))))))

(defun agent-ui-test-auc-check ()
  "The replaced images' check, run now rather than by its timer."
  (should (timerp agent-ui--images-timer))
  (cancel-timer agent-ui--images-timer)
  (agent-ui--images-check))

(defun agent-ui-test-auc-picture-data (w)
  "The :data of an SVG `picture' W wide."
  (format "<svg width=\"%s\" height=\"16\"/>" w))

(ert-deftest agent-ui-canvas/a-replaced-image-flushed ()
  "An image a component's redraw replaced (an update, an animation's frame):
flushed from Emacs's image cache, which kept it 300 s (an animated panel's
row: 4 GB), once shown in no canvas.  Not at the next check, 2 s later: a
flush garbages the frame (all of it drawn again); a minute after it was
replaced, with the others replaced by then.  One still shown, `equal' to
it, kept."
  (agent-ui-test-auc
    (agent-ui-test-auc-images
      (agent-ui-show '(:id "a" :type "picture" :w 10))
      (agent-ui-show '(:id "b" :type "picture" :w 20))
      (with-current-buffer canvas
        (agent-ui--flush)
        (should (zerop (hash-table-count agent-ui--images-replaced)))
        ;; a's 10 replaced (shown nowhere since), b's 20 too (but a shows
        ;; one equal to it).
        (agent-ui-update "a" '(:w 20))
        (agent-ui-update "b" '(:w 30))
        (agent-ui--flush)
        (should (= (hash-table-count agent-ui--images-replaced) 2))
        ;; 2 s later: none flushed (it was every 2 s), checked again later.
        (cl-incf now 2)
        (agent-ui-test-auc-check)
        (should-not flushed)
        (should (timerp agent-ui--images-timer))
        ;; A minute after they were replaced: on every frame (t), the canvas
        ;; may be shown in any.
        (cl-incf now 58)
        (agent-ui-test-auc-check)
        (should (equal flushed `((,(agent-ui-test-auc-picture-data 10) . t))))
        (should (zerop (hash-table-count agent-ui--images-replaced)))
        (should-not agent-ui--images-timer)
        ;; Removed: its image too, a minute after that flush.
        (setq flushed nil)
        (agent-ui-remove "b")
        (cl-incf now 30)
        (agent-ui-test-auc-check)
        (should-not flushed)
        (cl-incf now 30)
        (agent-ui-test-auc-check)
        (should (equal flushed `((,(agent-ui-test-auc-picture-data 30) . t))))))))

(ert-deftest agent-ui-canvas/a-minutes-replaced-images-flushed-together ()
  "Images replaced one each second (a countdown's, a timeline's): flushed
together, once a minute (each flush draws the whole frame again), those
replaced a minute ago at least."
  (agent-ui-test-auc
    (agent-ui-test-auc-images
      (agent-ui-show '(:id "a" :type "picture" :w 0))
      (with-current-buffer canvas
        (agent-ui--flush)
        (let ((flushes 0))
          (dotimes (second 180)
            (setq flushed nil)
            (agent-ui-update "a" `(:w ,(1+ second)))
            (agent-ui--flush)
            (cl-incf now 1)
            (when (zerop (% second 2))
              (agent-ui-test-auc-check))
            (when flushed
              (cl-incf flushes)
              ;; Those replaced over a minute ago, all of them.
              (should (cl-every (lambda (image)
                                  (<= (string-to-number (substring (car image) 12)) (- second 59)))
                                flushed))))
          ;; In 3 minutes: 2 flushes (the first a minute after the first
          ;; image), not 90.
          (should (= flushes 2))
          (should (<= (hash-table-count agent-ui--images-replaced) 120)))))))

(ert-deftest agent-ui-canvas/an-animations-repeating-images-kept ()
  "An animation's frames that come back (a bar without an end: its block's
places, again and again) stay in the image cache while it runs, not
flushed and rendered anew; once it's stopped, flushed a minute after."
  (agent-ui-test-auc
    (agent-ui-test-auc-images
      (agent-ui-define cycler "A still line, then one of 3 SVGs by its tick." :animated t
        :text (lambda (_props ctx)
                (concat "still\n" (propertize "pic" 'display
                                              (list 'image :type 'svg :scale 1
                                                    :data (agent-ui-test-auc-picture-data (% (plist-get ctx :tick) 3)))))))
      (agent-ui-show '(:id "c" :type "cycler"))
      (with-current-buffer canvas
        (agent-ui--flush)
        (save-window-excursion
          (switch-to-buffer canvas)
          (let ((agent-ui-animation-share 1000))
            ;; 3 minutes of frames, a check every 2 s.
            (dotimes (i 900)
              (agent-ui--frame canvas)
              (cl-incf now 0.2)
              (when (zerop (% i 10))
                (agent-ui-test-auc-check)))))
        (should-not flushed)
        (should (<= (hash-table-count agent-ui--images-replaced) 3))
        ;; Stopped: the 2 not shown flushed a minute after.
        (agent-ui-show '(:id "c" :type "picture" :w 99))
        (agent-ui--flush)
        (cl-incf now 61)
        (agent-ui-test-auc-check)
        (should (= (length flushed) 3))
        (should (zerop (hash-table-count agent-ui--images-replaced)))))))

(ert-deftest agent-ui-canvas/replaced-images-flushed-at-once-when-the-cache-grows ()
  "The image cache grown by `agent-ui--image-flush-bytes' (big images, made
fast, as an animated panel's row was: 50 MB a second): the images replaced
flushed at the next check, whenever they were replaced."
  (agent-ui-test-auc
    (agent-ui-test-auc-images
      (agent-ui-show '(:id "a" :type "picture" :w 10))
      (with-current-buffer canvas
        (agent-ui--flush)
        (setq cache 1000)
        (agent-ui-update "a" '(:w 20))
        (agent-ui--flush)
        ;; Grown, but not by as much: kept.
        (cl-incf cache (1- agent-ui--image-flush-bytes))
        (cl-incf now 2)
        (agent-ui-test-auc-check)
        (should-not flushed)
        ;; Emacs evicted some (the cache smaller): grown counted from there.
        (setq cache 500)
        (cl-incf now 2)
        (agent-ui-test-auc-check)
        (agent-ui-update "a" '(:w 30))
        (agent-ui--flush)
        (setq cache (+ 500 agent-ui--image-flush-bytes))
        (cl-incf now 2)
        (agent-ui-test-auc-check)
        (should (equal (sort (mapcar #'car flushed) #'string<)
                       (list (agent-ui-test-auc-picture-data 10) (agent-ui-test-auc-picture-data 20))))
        (should (zerop (hash-table-count agent-ui--images-replaced)))))))

(ert-deftest agent-ui-canvas/a-replaced-image-shown-in-another-canvas-kept ()
  "An image replaced in a canvas, `equal' to one another canvas shows: not
flushed (the same to the image cache), and no longer kept to flush."
  (agent-ui-test-auc
    (agent-ui-test-auc-images
      (let ((other (agent-ui-canvas "test-other-canvas")))
        (unwind-protect
            (progn
              (agent-ui-show '(:id "o" :type "picture" :w 10) :canvas other)
              (agent-ui-show '(:id "a" :type "picture" :w 10))
              (with-current-buffer canvas
                (agent-ui--flush)
                (agent-ui-update "a" '(:w 20))
                (agent-ui--flush)
                (cl-incf now 60)
                (agent-ui-test-auc-check)
                (should-not flushed)
                (should (zerop (hash-table-count agent-ui--images-replaced)))))
          (kill-buffer other))))))

(ert-deftest agent-ui-canvas/timers-stopped-when-killed ()
  (agent-ui-test-auc
    (agent-ui-show '(:id "s" :type "spinner"))
    (agent-ui-update "s" '(:title "x"))
    (let ((timers (with-current-buffer canvas
                    (list agent-ui--redraw-timer agent-ui--clock))))
      (should (cl-every #'timerp timers))
      (kill-buffer canvas)
      (dolist (timer timers)
        (should-not (memq timer timer-list))))
    ;; The macro kills it again: a live one.
    (setq canvas (agent-ui-canvas))))

;; ====== A PANEL'S CHILDREN ======

(defconst agent-ui-test-auc-panel-type (gethash 'panel agent-ui--types)
  "The real panel type (the tests' registry, bound in each test, lacks it).")

(defun agent-ui-test-auc-with-panels ()
  "The real panel type, in the tests' registry."
  (puthash 'panel agent-ui-test-auc-panel-type agent-ui--types))

(defconst agent-ui-test-auc-panel
  '(:id "dash" :type "panel" :layout "row" :min-width 5
    :children ((:id "a" :type "meter" :value 1)
               (:type "panel" :border :false :children ((:id "b" :type "meter" :value 2)))))
  "A panel: a, and b in a panel in it.")

(ert-deftest agent-ui-canvas/a-panels-children-by-id ()
  (agent-ui-test-auc
    (agent-ui-test-auc-with-panels)
    (agent-ui-show agent-ui-test-auc-panel)
    ;; Listed after their panel; one without an id given its place's
    ;; (doom-ht6.51).
    (should (equal (agent-ui-components)
                   '((:id "dash" :type "panel") (:id "a" :type "meter" :panel "dash")
                     (:id "dash.2" :type "panel" :panel "dash") (:id "b" :type "meter" :panel "dash"))))
    (should (equal (agent-ui-get "b") '(:id "b" :type "meter" :value 2)))
    ;; Updated by its own id: its panel redrawn.
    (agent-ui-update "b" '(:value 7))
    (agent-ui-test-auc-flush)
    (should (string-match-p "1/10 +│ 7/10" (agent-ui-test-auc-text)))
    (should (equal (plist-get (agent-ui-get "b") :value) 7))
    ;; Appended to.
    (agent-ui-append "a" '(:marks ("x")))
    (agent-ui-test-auc-flush)
    (should (string-match-p "1/10 x" (agent-ui-test-auc-text)))
    ;; Shown again by its id: replaced in its place.
    (agent-ui-show '(:id "a" :type "spinner"))
    (agent-ui-test-auc-flush)
    (should (string-match-p "spin [0-9]+ +│ 7/10" (agent-ui-test-auc-text)))
    ;; Removed: out of its panel.
    (agent-ui-remove "a")
    (agent-ui-test-auc-flush)
    (should-not (agent-ui--find-child (agent-ui-get "dash") "a"))
    (should (string-match-p "7/10" (agent-ui-test-auc-text)))
    (should (string-match-p "no component \"a\"" (agent-ui-test-auc-message #'agent-ui-get "a")))))

(ert-deftest agent-ui-canvas/a-childs-id-taken ()
  (agent-ui-test-auc
    (agent-ui-test-auc-with-panels)
    (agent-ui-show agent-ui-test-auc-panel)
    (should (string-match-p "the id \"b\" is taken"
                            (agent-ui-test-auc-message #'agent-ui-show '(:id "other" :type "panel" :children ((:id "b" :type "meter"))))))
    ;; A wrong change to a child: refused, the panel as it was.
    (should (string-match-p "must be a number" (agent-ui-test-auc-message #'agent-ui-update "b" '(:value "x"))))
    (should (equal (plist-get (agent-ui-get "b") :value) 2))))

(ert-deftest agent-ui-canvas/a-childs-text-knows-it ()
  (agent-ui-test-auc
    (agent-ui-test-auc-with-panels)
    (agent-ui-show agent-ui-test-auc-panel)
    (with-current-buffer canvas
      (agent-ui--flush)
      (goto-char (point-min))
      (search-forward "2/10")
      (should (equal (get-text-property (match-beginning 0) 'agent-ui-child) "b"))
      (should (equal (get-text-property (match-beginning 0) 'agent-ui-id) "dash"))
      ;; Its link, its start.
      (should (equal (get-text-property (agent-ui--component-start canvas "b") 'agent-ui-child) "b")))))

(ert-deftest agent-ui-canvas/drawn-in-its-own-buffer-whatever-is-current ()
  "A component drawn while another buffer is current (what showed its canvas
selected another window, its buffer current): drawn in its canvas, the
other buffer untouched (a session's start was replaced by a component)."
  (agent-ui-test-auc
    (let ((other (agent-ui-test-buffer "agent-ui-other" "Other text.\n")))
      (unwind-protect
          (progn
            ;; Showing the canvas makes another buffer current.
            (let ((agent-ui-display-function (lambda (_canvas) (set-buffer other))))
              (agent-ui-show '(:id "m" :type "meter" :value 3 :max 4)))
            (should (equal (with-current-buffer other (buffer-string)) "Other text.\n"))
            (with-current-buffer canvas
              (should (string-search "3/4" (buffer-string)))
              (should (eq (marker-buffer (agent-ui--entry-end (gethash "m" agent-ui--entries))) canvas)))
            ;; Drawn again from the other buffer: in the canvas still.
            (with-current-buffer other
              (agent-ui--draw (gethash "m" (buffer-local-value 'agent-ui--entries canvas))
                              (with-current-buffer canvas (agent-ui--context)))
              (should (equal (buffer-string) "Other text.\n"))))
        (kill-buffer other)))))

;; doom-ht6.172
(ert-deftest agent-ui-canvas/a-canvas-redisplays-only-what-changed ()
  "A canvas's lines are cut, not wrapped, and left to right, whatever the
defaults: with words wrapped (Doom's default) or a paragraph's direction
looked up, Emacs laid out every line in sight again at each change (an
animation's frame), not only those that changed (try_window_id)."
  (let ((wrap (default-value 'word-wrap))
        (direction (default-value 'bidi-paragraph-direction)))
    (unwind-protect
        (progn
          (setq-default word-wrap t bidi-paragraph-direction nil)
          (with-temp-buffer
            (agent-ui-canvas-mode)
            (should truncate-lines)
            (should-not word-wrap)
            (should (eq bidi-paragraph-direction 'left-to-right))))
      (setq-default word-wrap wrap bidi-paragraph-direction direction))))

(ert-deftest agent-ui-canvas/a-canvas-made ()
  (agent-ui-test-auc
    (should (equal (buffer-name canvas) (format "Agent UI: %s" agent-ui-default-canvas)))
    (with-current-buffer canvas
      (should (eq major-mode 'agent-ui-canvas-mode))
      (should buffer-read-only)
      (should truncate-lines)
      ;; Its keys: g redraws it, q kills it.
      (should (eq (lookup-key agent-ui-canvas-mode-map "g") #'agent-ui-canvas-redraw))
      (should (eq (lookup-key agent-ui-canvas-mode-map "q") #'agent-ui-quit)))
    ;; The same one again; others by name.
    (should (eq (agent-ui-canvas) canvas))
    (let ((other (agent-ui-canvas "other-test")))
      (unwind-protect
          (progn (should-not (eq other canvas))
                 (should (memq other (agent-ui-canvases)))
                 (should (memq canvas (agent-ui-canvases))))
        (kill-buffer other)))
    ;; Not a canvas: an error.
    (with-temp-buffer
      (should (string-match-p "isn't a live canvas"
                              (agent-ui-test-auc-message #'agent-ui-show '(:type "meter")
                                                 :canvas (current-buffer)))))))

;; doom-ht6.154
(ert-deftest agent-ui-canvas/a-title-given ()
  "A canvas showing several components, given a title: its bar and its
tab say it (they said Canvas, or its name), but a lone panel's, more
precise; taken back with \"\", or with its components when it's cleared;
its newlines spaces; the same title again, nothing told."
  (let ((panel (agent-ui-type "panel")))
    (agent-ui-test-auc
      (puthash 'panel panel agent-ui--types)
      (let* ((told 0)
             (agent-ui-title-changed-hook (list (lambda () (cl-incf told)))))
        (agent-ui-show '(:id "a" :type "meter"))
        (agent-ui-show '(:id "b" :type "meter"))
        (should-not (agent-ui-canvas-title canvas))
        (should-not (agent-ui-canvas-label canvas))
        (should (equal (agent-ui-set-title "  Demo\nrun ") "Demo run"))
        (should (= told 1))
        (should (equal (agent-ui-canvas-title canvas) "Demo run"))
        (should (equal (agent-ui-canvas-label canvas) "Agent UI: Demo run"))
        (agent-ui-set-title "Demo run")
        (should (= told 1))
        ;; Drawn as before: it names the canvas, not a component.
        (agent-ui-test-auc-flush)
        (should (equal (agent-ui-test-auc-text) "0/10\n\n0/10\n\n"))
        ;; A lone panel with a title: its title, as ever; gone, the given one.
        (agent-ui-remove "a")
        (agent-ui-remove "b")
        (agent-ui-show '(:id "p" :type "panel" :title "Release" :children ((:id "m" :type "meter"))))
        (should (equal (agent-ui-canvas-title canvas) "Release"))
        (agent-ui-show '(:id "c" :type "meter"))
        (should (equal (agent-ui-canvas-title canvas) "Demo run"))
        ;; Taken back.
        (should-not (agent-ui-set-title ""))
        (should-not (agent-ui-canvas-title canvas))
        ;; Told each time: the panel come and gone too.
        (should (= told 4))
        (agent-ui-set-title "Again")
        (agent-ui-clear)
        (should-not (agent-ui-canvas-title canvas))
        (should-not (buffer-local-value 'agent-ui--given-title canvas))
        (should (= told 6))))))

;; doom-ht6.156
(ert-deftest agent-ui-canvas/panels-titles-in-their-borders ()
  "Panels with borders on a session's canvas: each its title in its top
border, none over it.  One left alone: its title on its bar (see
`agent-ui-canvas-title'), its border plain.  Another component shown: in
its border again."
  (let ((panel (agent-ui-type "panel")))
    (agent-ui-test-auc
      (puthash 'panel panel agent-ui--types)
      (agent-ui-show '(:id "p" :type "panel" :title "Release" :children ((:id "m" :type "meter"))))
      (agent-ui-show '(:id "q" :type "panel" :title "Health" :children ((:id "n" :type "meter"))))
      (agent-ui-test-auc-flush)
      (let ((text (agent-ui-test-auc-text)))
        (should (string-match-p "^╭─ Release ─+╮$" text))
        (should (string-match-p "^╭─ Health ─+╮$" text))
        (should-not (string-match-p "^\\(Release\\|Health\\)$" text)))
      (agent-ui-remove "q")
      (agent-ui-test-auc-flush)
      (should (equal (agent-ui-canvas-title canvas) "Release"))
      (should (string-match-p "\\`╭─+╮$" (agent-ui-test-auc-text)))
      (should-not (string-search "Release" (agent-ui-test-auc-text)))
      (agent-ui-show '(:id "c" :type "meter"))
      (agent-ui-test-auc-flush)
      (should (string-match-p "^╭─ Release ─+╮$" (agent-ui-test-auc-text))))))

(ert-deftest agent-ui-canvas/a-title-given-wrong-or-early ()
  "A title that isn't text, or for a canvas going by a name of its own (a
dashboard): refused. For a canvas not there yet: it's made, its pane not
opened (its first component opens it); taken back from one not there:
nothing made."
  (agent-ui-test-auc
    (should (string-match-p "give a title, text" (agent-ui-test-auc-message #'agent-ui-set-title 5)))
    (with-current-buffer canvas (setq-local agent-ui-canvas-name "service"))
    (should (string-match-p "goes by its name, service: it takes no title"
                            (agent-ui-test-auc-message #'agent-ui-set-title "X")))
    (should-not (agent-ui-canvas-title canvas))
    (let ((other (make-temp-name "titled-")))
      (unwind-protect
          (progn
            (should-not (agent-ui-set-title "" :canvas other))
            (should-not (get-buffer (agent-ui-canvas-buffer-name other)))
            (should (equal (agent-ui-set-title "Early" :canvas other) "Early"))
            (let ((buffer (get-buffer (agent-ui-canvas-buffer-name other))))
              (should buffer)
              (should-not (memq buffer agent-ui-test-auc-displayed))
              (should-not (agent-ui-canvas-shows-p buffer))
              (should (equal (agent-ui-canvas-title buffer) "Early"))
              (agent-ui-show '(:id "x" :type "meter") :canvas other)
              (should (memq buffer agent-ui-test-auc-displayed))
              (should (equal (agent-ui-canvas-title buffer) "Early"))))
        (when (get-buffer (agent-ui-canvas-buffer-name other))
          (kill-buffer (agent-ui-canvas-buffer-name other)))))))

;;; agent-ui-canvas-tests.el ends here
