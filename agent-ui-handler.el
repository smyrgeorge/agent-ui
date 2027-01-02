;;; agent-ui-handler.el --- Sliders and actions calling Emacs Lisp  -*- lexical-binding: t; -*-

;; Copyright (C) 2027 Yorgos S.

;; Author: Yorgos S. <https://github.com/smyrgeorge>
;; Assisted-by: Claude:claude-opus-5-6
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

;; Agent UI's handlers: named functions a slider and a component's actions
;; call, instead of sending a prompt to the agent, to control something in
;; Emacs.
;;
;;   (agent-ui-define-handler knot-spin
;;     "Spin of the 3D knot."
;;     (lambda (value _component) (my/knot :spin value)))
;;
;;   {"id": "spin", "type": "slider", "min": -5, "max": 10, "value": 1,
;;    "handler": "knot-spin",
;;    "actions": [{"label": "Reset", "handler": "knot-spin", "value": 0}]}
;;
;; A component names one, never holds its code: components are saved with
;; sessions, dashboards live in repositories.  Handlers are the user's
;; (their config), an agent's once the user kept it (agent-ui-staging.el),
;; or a dashboard's own (its :handlers, `agent-ui-own-handlers'), once it's
;; trusted.  A canvas holding its buttons back (`agent-ui-actions-held': a
;; dashboard not trusted) calls none, whoever defined it: its file could
;; name it with a value of its own.
;;
;; What's wrong is said under the component: no such handler, one that
;; failed, one that was slow (Emacs frozen meanwhile).  Those notices are
;; the canvas's, not the component's: they aren't saved with it.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'agent-ui-core)

;; The canvas's (agent-ui-canvas.el), loaded where a component is shown.
(defvar agent-ui--in-section)
;; Its arglist unsaid: `check-declare' counts a `cl-defun's &key as an argument.
(declare-function agent-ui-get "agent-ui-canvas" t)
(declare-function agent-ui--resolve "agent-ui-canvas" (id))
(declare-function agent-ui--redraw-anew "agent-ui-canvas" (entry))
(declare-function agent-ui--redraw-showing "agent-ui-canvas" (shows-p))

;; ====== VARIABLES ======

(defvar agent-ui-handler-pace 0.25
  "Seconds between a slider's calls of its handler, from the last one's end.
The first move calls it at once; moved again sooner, the last value is
sent once they passed.")

(defvar agent-ui-handler-slow 0.1
  "Seconds a handler may take before its component says how long it took.
Emacs is frozen meanwhile.")

(defvar agent-ui-handler--registry (make-hash-table :test #'equal)
  "The handlers, by name (a string): (DOC . FUNCTION) each.")

(cl-defstruct (agent-ui-handler--state (:constructor agent-ui-handler--make-state)
                                       (:conc-name agent-ui-handler--))
  "A component's calls: WAITING, its slider's next (NAME . VALUE), and the
TIMER that makes it; RUNNING, while its slider's handler runs; ENDED, when
that last ended (`float-time'), the next at least GAP seconds later; NOTES,
what its last call had wrong: (NAME (FACE . TEXT)...)."
  waiting timer running ended gap notes)

(defvar-local agent-ui-handler--states nil
  "In a canvas: its components' `agent-ui-handler--state's, by key.")

;; ====== DEFINING ONE ======

(defun agent-ui--register-handler (name doc function)
  "Define the handler NAME, documented by DOC, calling FUNCTION.
See `agent-ui-define-handler'; replaces one so named."
  (unless (and (symbolp name) (agent-ui--handler-name-p (symbol-name name)))
    (agent-ui--fail "%S: a handler's name is a symbol of a-z, 0-9 and -" name))
  (unless (stringp doc)
    (agent-ui--fail "%s: no documentation string" name))
  (unless (functionp function)
    (agent-ui--fail "%s: %S isn't a function" name function))
  (puthash (symbol-name name) (cons doc function) agent-ui-handler--registry)
  (agent-ui-handler--redraw name)
  name)

(defmacro agent-ui-define-handler (name doc function)
  "Define NAME, a handler: a function a slider or an action calls.

DOC says what it does.  FUNCTION is called with VALUE and COMPONENT, and
what it returns is ignored:
  VALUE      a slider's new value (a number); an action's \"value\", nil
             without one (JSON's false is :false)
  COMPONENT  the component it's called from, its properties as they are
             now: (:id \"spin\" :type \"slider\" :value 3 ...)

  (agent-ui-define-handler knot-spin
    \"Spin of the 3D knot.\"
    (lambda (value _component) (my/knot :spin value)))

A component names it: \"handler\": \"knot-spin\".  It runs in the canvas, in
Emacs's only thread: keep it quick.  Defining a handler again replaces it."
  (declare (indent defun) (doc-string 2))
  `(agent-ui--register-handler ',name ,doc ,function))

(defun agent-ui-undefine-handler (name)
  "Forget the handler NAME (a symbol)."
  (remhash (symbol-name name) agent-ui-handler--registry)
  (agent-ui-handler--redraw name))

(defun agent-ui-handler-p (name)
  "Whether a handler NAME (a symbol) is defined, not a dashboard's own."
  (and (gethash (symbol-name name) agent-ui-handler--registry) t))

(defun agent-ui-handler--redraw (name)
  "Redraw the components naming the handler NAME: it came, or went."
  (when (featurep 'agent-ui-canvas)
    (agent-ui--redraw-showing
     (lambda (component) (member (symbol-name name) (agent-ui--component-handlers component))))))

(defun agent-ui-handler--find (name)
  "The handler NAME (a string) for the current canvas: (DIRECTORY . FUNCTION).
The canvas's own (`agent-ui-own-handlers', run in its DIRECTORY) before
the others (DIRECTORY nil); nil if there's none."
  (if-let* ((own (assoc name (cdr agent-ui-own-handlers))))
      (cons (car agent-ui-own-handlers) (cdr own))
    (when-let* ((defined (gethash name agent-ui-handler--registry)))
      (cons nil (cdr defined)))))

;; ====== WHAT'S SAID OF THEM ======

(defconst agent-ui-handler--held "isn't called: this dashboard isn't trusted"
  "What's said of a handler in a canvas holding its buttons back.")

(defun agent-ui-handler-action-help (action)
  "The hover text of ACTION, one with a handler: what RET calls.
\"RET: call the handler knot-spin with 0 (Spin of the 3D knot.)\", after
its own help if it has one."
  (let* ((name (plist-get action :handler))
         (doc (and (not (assoc name (cdr agent-ui-own-handlers)))
                   (car (gethash name agent-ui-handler--registry))))
         (does (if agent-ui-actions-held
                   (format "the handler %s %s" name agent-ui-handler--held)
                 (concat "call the handler " name
                         (when (plist-member action :value)
                           (concat " with " (agent-ui--show-value (plist-get action :value))))
                         (when doc
                           (format " (%s)" (substring-no-properties (car (split-string doc "\n")))))))))
    (if-let* ((help (plist-get action :help)))
        (format "RET: %s: %s" help does)
      (concat "RET: " does))))

(defun agent-ui-handler-notices (component ctx)
  "What's wrong with COMPONENT's handlers, as lines under it in CTX; or nil.
Its canvas holding them back; else those not defined, then what its last
call had wrong."
  (let* ((names (agent-ui--component-handlers component))
         (state (and agent-ui-handler--states
                     (gethash (plist-get ctx :id) agent-ui-handler--states)))
         (notes (and state (agent-ui-handler--notes state)))
         (lines (if agent-ui-actions-held
                    (mapcar (lambda (name) (cons 'agent-ui-warning (format "Handler %s %s" name agent-ui-handler--held)))
                            names)
                  (append
                   (cl-loop for name in names
                            unless (agent-ui-handler--find name)
                            collect (cons 'agent-ui-warning (format "Handler %s isn't defined" name)))
                   ;; Its last call's handler still one of its own.
                   (and (member (car notes) names) (cdr notes))))))
    (when lines
      (mapconcat (pcase-lambda (`(,face . ,text))
                   (propertize (agent-ui-wrap (concat "⚠ " text) (or (plist-get ctx :width) 80)) 'face face))
                 lines "\n"))))

;; ====== CALLING ONE ======

(defun agent-ui-handler--state-of (key)
  "The state of the current canvas's component KEY, made if it has none."
  (unless agent-ui-handler--states
    (setq agent-ui-handler--states (make-hash-table :test #'equal)))
  (or (gethash key agent-ui-handler--states)
      (puthash key (agent-ui-handler--make-state) agent-ui-handler--states)))

(defun agent-ui-handler--component (key)
  "The current canvas's component KEY, its properties; nil if it's gone."
  (ignore-error agent-ui-error (agent-ui-get key :canvas (current-buffer))))

(defun agent-ui-handler-press (name value)
  "Call the handler NAME with VALUE for the component whose button is pressed.
At once, each time.  Its slider's value waiting goes first: a Reset
pressed right after a move isn't undone by it."
  (unless (derived-mode-p 'agent-ui-canvas-mode)
    (user-error "A handler is called from its canvas"))
  (let ((key (or agent-ui-pressed (agent-ui--key-at (point)))))
    (when-let* ((state (and agent-ui-handler--states (gethash key agent-ui-handler--states))))
      (agent-ui-handler--call-waiting key state))
    (agent-ui-handler--call name value key)))

(defun agent-ui-handler-move (name value key)
  "Call the handler NAME with VALUE, the slider KEY's of the current canvas.
At once, or once its last call ended `agent-ui-handler-pace' ago (as long
as that call took, if longer), with the last value by then."
  (setf (agent-ui-handler--waiting (agent-ui-handler--state-of key)) (cons name value))
  (agent-ui-handler--next key))

(defun agent-ui-handler--next (key)
  "Make the slider KEY's waiting call, now or when its time comes.
Nothing while its handler runs (it let a timer or a key in): made after."
  (when-let* ((state (gethash key agent-ui-handler--states))
              ((agent-ui-handler--waiting state))
              ((not (agent-ui-handler--running state)))
              ((not (agent-ui-handler--timer state))))
    (let ((wait (if-let* ((ended (agent-ui-handler--ended state)))
                    ;; The clock set back: its gap, not hours.
                    (min (agent-ui-handler--gap state)
                         (- (+ ended (agent-ui-handler--gap state)) (float-time)))
                  0)))
      (if (> wait 0)
          (setf (agent-ui-handler--timer state)
                (run-with-timer wait nil #'agent-ui-handler--due (current-buffer) key))
        (agent-ui-handler--call-waiting key state)))))

(defun agent-ui-handler--due (canvas key)
  "The time of the waiting call of CANVAS's slider KEY came: made."
  (when (buffer-live-p canvas)
    (with-current-buffer canvas
      (when-let* ((state (gethash key agent-ui-handler--states)))
        ;; KEY is a key, whatever the timer came in.
        (let ((agent-ui--in-section nil))
          (agent-ui-handler--call-waiting key state))))))

(defun agent-ui-handler--call-waiting (key state)
  "Make the waiting call of the slider KEY, of STATE, if there's one.
Not if the slider has another handler by now (an agent's update)."
  (agent-ui-handler--cancel state)
  (when-let* (((not (agent-ui-handler--running state)))
              (waiting (agent-ui-handler--waiting state)))
    (setf (agent-ui-handler--waiting state) nil)
    (when (equal (plist-get (agent-ui-handler--component key) :handler) (car waiting))
      (agent-ui-handler--call (car waiting) (cdr waiting) key t))))

(defun agent-ui-handler--call (name value key &optional paced)
  "Call the handler NAME with VALUE for the current canvas's component KEY.
Not in a canvas holding its buttons back: checked here, whatever was drawn.
PACED: a slider's, its next call counted from this one's end."
  (when-let* ((component (agent-ui-handler--component key)))
    (pcase (and (not agent-ui-actions-held) (agent-ui-handler--find name))
      (`(,directory . ,function)
       (agent-ui-handler--run name function (or directory default-directory) value component key paced))
      (_ (message "Agent UI: the handler %s %s" name
                  (if agent-ui-actions-held agent-ui-handler--held "isn't defined"))))))

(defun agent-ui-handler--run (name function directory value component key paced)
  "Call FUNCTION, the handler NAME, in DIRECTORY, with VALUE and COMPONENT.
COMPONENT is the current canvas's, of KEY.  Its error, and how long it
took, kept for its notices.  PACED as in `agent-ui-handler--call'."
  (let ((canvas (current-buffer))
        (state (agent-ui-handler--state-of key))
        (start (float-time))
        ;; What's said if it's left by C-g.
        (failed "quit"))
    (when paced
      (setf (agent-ui-handler--running state) t))
    (unwind-protect
        (condition-case err
            (save-current-buffer
              (let ((default-directory directory))
                (funcall function value component))
              (setq failed nil))
          (error (setq failed (agent-ui-error-message err))))
      (when paced
        (setf (agent-ui-handler--running state) nil))
      (when (buffer-live-p canvas)
        (with-current-buffer canvas
          (agent-ui-handler--ran name key failed (- (float-time) start) paced))))))

(defun agent-ui-handler--ran (name key failed took paced)
  "The handler NAME ran for the current canvas's component KEY: noted.
FAILED is its error's text, or nil; TOOK the seconds it took; PACED as in
`agent-ui-handler--call'.  Nothing if the component is gone (its handler
removed it)."
  (when (agent-ui-handler--component key)
    (let* ((state (agent-ui-handler--state-of key))
           (wrong (delq nil
                        (list (when failed
                                (cons 'agent-ui-error
                                      (format "Handler %s failed: %s" name (agent-ui-handler--line failed))))
                              (when (> took agent-ui-handler-slow)
                                (cons 'agent-ui-warning
                                      (format "Handler %s took %.2f s, Emacs frozen meanwhile" name took))))))
           (notes (and wrong (cons name wrong))))
      (when paced
        (setf (agent-ui-handler--ended state) (float-time)
              (agent-ui-handler--gap state) (max agent-ui-handler-pace took)))
      (unless (equal notes (agent-ui-handler--notes state))
        (setf (agent-ui-handler--notes state) notes)
        (agent-ui--redraw-anew (car (agent-ui--resolve key))))
      (agent-ui-handler--next key))))

(defun agent-ui-handler--line (text)
  "TEXT, an error's, on one line, 200 characters at most, plain."
  (truncate-string-to-width (replace-regexp-in-string "[\n\r\t ]+" " " (substring-no-properties text))
                            200 nil nil "…"))

;; ====== GONE ======

(defun agent-ui-handler--cancel (state)
  "Stop STATE's timer, if it has one."
  (when (timerp (agent-ui-handler--timer state))
    (cancel-timer (agent-ui-handler--timer state)))
  (setf (agent-ui-handler--timer state) nil))

(defun agent-ui-handler--removed (key)
  "Forget component KEY, gone from the current canvas: its waiting call too.
One of `agent-ui--removed-handlers'."
  (when-let* ((state (and agent-ui-handler--states (gethash key agent-ui-handler--states))))
    (agent-ui-handler--cancel state)
    (remhash key agent-ui-handler--states)))

(defun agent-ui-handler-forget-calls ()
  "Forget the current canvas's calls: those waiting, what went wrong."
  (when agent-ui-handler--states
    (mapc #'agent-ui-handler--removed (hash-table-keys agent-ui-handler--states))))

(provide 'agent-ui-handler)

;;; agent-ui-handler.el ends here
